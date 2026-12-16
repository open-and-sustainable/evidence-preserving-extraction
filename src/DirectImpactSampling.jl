module DirectImpactSampling

using Dates, DuckDB, JSON, SHA, Tables, TOML
export draw_direct_sample, load_selected_news, pinned_file

digest(path) = bytes2hex(open(sha256, path))

function pinned_file(root, entry)
    path = joinpath(root, entry["path"])
    filesize(path) == entry["bytes"] && digest(path) == entry["sha256"] || error("Changed input: $path")
    path
end

function reference_draw(path, plan, partition)
    sampling = plan["sampling"]
    axes = plan["scoring"]["reference_axes"]
    rows = [JSON.parse(line) for line in eachline(path)]
    eligible = filter(r -> r["partition"] in ("development", "evaluation"), rows)
    cutoffs = Dict{String,Vector{Int}}()
    bins = sampling["positive_bins"]
    for field in axes
        values = sort!([r["normalized"][field]["value"] for r in eligible
            if r["normalized"][field]["status"] == "reported" && r["normalized"][field]["value"] > 0])
        cutoffs[field] = isempty(values) ? Int[] : [values[cld(i * length(values), bins)] for i in 1:bins]
    end
    labels = ["missing", "unparsed", "zero", ["positive_decile_" * lpad(i, 2, '0') for i in 1:bins]...]
    first_year, last_year, width = sampling["first_year"], sampling["last_year"], sampling["year_band_width"]
    strata = Dict((y, field, label) => Set{String}() for y in first_year:width:last_year for field in axes for label in labels)
    starts = Dict{String,Int}()
    part = filter(r -> r["partition"] == partition, eligible)
    for r in part
        id = r["episode_id"]
        y = year(Date(r["begin_date"]))
        starts[id] = min(get(starts, id, y), y)
    end
    row_bins = Dict{String,Dict{String,String}}()
    for r in part
        episode = r["episode_id"]
        y = starts[episode]
        first_year <= y <= last_year || continue
        band = first_year + fld(y - first_year, width) * width
        row_bins[r["event_id"]] = Dict(field => begin
            m = r["normalized"][field]
            label = if m["status"] == "reported"
                m["value"] == 0 ? "zero" : labels[3 + findfirst(>=(m["value"]), cutoffs[field])]
            else
                m["status"] == "unparsed" ? "unparsed" : "missing"
            end
            push!(strata[(band, field, label)], episode)
            label
        end for field in axes)
    end
    sampled = Set{String}()
    draws = map(sort!(collect(keys(strata)))) do key
        band, field, label = key
        rank(id) = (bytes2hex(sha256(join((sampling["seed"], "episode", partition, band, field, label, id), '\0'))), id)
        pool = sort!(collect(strata[key]); by=rank)
        selected = first(pool, min(length(pool), sampling["episodes_per_stratum"]))
        union!(sampled, selected)
        (; band_start=band, band_end=min(last_year, band + width - 1), field, bin=label,
            frame_size=length(pool), selected)
    end
    (; sampled, draws, row_bins, cutoffs)
end

function draw_direct_sample(repo, root, plan, partition)
    manifest = TOML.parsefile(joinpath(repo, plan["preparation_manifest"]))
    prepared(name) = pinned_file(root, only(f for f in manifest["derived_files"] if basename(f["path"]) == name))
    refs = reference_draw(prepared("references.jsonl"), plan, partition)
    sampling = plan["sampling"]
    db = DuckDB.DB()
    try
        q(sql, args=Any[]) = DuckDB.execute(db, sql, args)
        rows(sql, args=Any[]) = [Dict(string(k) => (ismissing(v) ? nothing : v) for (k, v) in pairs(r)) for r in Tables.rows(q(sql, args))]
        q("CREATE TEMP TABLE sampled (episode_id VARCHAR)")
        app = DuckDB.Appender(db, "sampled")
        try
            for id in sort!(collect(refs.sampled))
                DuckDB.append(app, id)
                DuckDB.end_row(app)
            end
        finally
            DuckDB.close(app)
        end
        q("""CREATE TEMP TABLE news AS SELECT document_id, source_shard, file_row_number, input_sha256, dateTime,
            min(document_id) OVER (PARTITION BY input_sha256) AS canonical_id
            FROM read_parquet(?) WHERE partition = ? AND year(dateTime) BETWEEN ? AND ?
            AND input_sha256 IS NOT NULL AND input_characters > 0""",
            [prepared("news-index.parquet"), partition, sampling["first_year"], sampling["last_year"]])
        lag_bands = join(("('" * lag * "')" for lag in sampling["lag_bands"]), ',')
        q("""CREATE TEMP TABLE candidates AS SELECT DISTINCT c.episode_id, c.lag_bucket, n.canonical_id, c.event_id
            FROM read_parquet(?) c JOIN sampled s USING (episode_id) JOIN news n USING (document_id)
            WHERE c.partition = ? AND c.lag_bucket IN (SELECT * FROM (VALUES $lag_bands))""",
            [prepared("news-candidates.parquet"), partition])
        q("""CREATE TEMP TABLE picked_episode AS SELECT episode_id, lag_bucket, canonical_id FROM (
            SELECT *, row_number() OVER (PARTITION BY episode_id, lag_bucket ORDER BY
                sha256(concat_ws('|', ?, 'article', episode_id, lag_bucket, canonical_id)), canonical_id) AS draw_order
            FROM (SELECT DISTINCT episode_id, lag_bucket, canonical_id FROM candidates)) WHERE draw_order <= ?""",
            [string(sampling["seed"]), sampling["articles_per_episode_lag"]])
        q("""CREATE TEMP TABLE archive AS SELECT canonical_id, min(year(dateTime)) AS publication_year
            FROM news GROUP BY canonical_id""")
        q("""CREATE TEMP TABLE picked_archive AS SELECT canonical_id, publication_year FROM (
            SELECT *, row_number() OVER (PARTITION BY publication_year ORDER BY
                sha256(concat_ws('|', ?, 'archive', publication_year, canonical_id)), canonical_id) AS draw_order
            FROM archive) WHERE draw_order <= ?""", [string(sampling["seed"]), sampling["archive_articles_per_year"]])
        annual = rows("""SELECT y AS publication_year, count(a.canonical_id) AS frame_size, count(p.canonical_id) AS picked
            FROM range(?, ?) AS years(y) LEFT JOIN archive a ON a.publication_year = y
            LEFT JOIN picked_archive p USING (canonical_id) GROUP BY y ORDER BY y""",
            [sampling["first_year"], sampling["last_year"] + 1])
        episode_lags = rows("""SELECT s.episode_id, l.lag_bucket, coalesce(c.frame_size,0) AS frame_size,
            coalesce(p.picked,0) AS picked FROM sampled s CROSS JOIN (VALUES $lag_bands) l(lag_bucket)
            LEFT JOIN (SELECT episode_id, lag_bucket, count(DISTINCT canonical_id) AS frame_size FROM candidates GROUP BY ALL) c
            USING (episode_id, lag_bucket) LEFT JOIN (SELECT episode_id, lag_bucket, count(*) AS picked
            FROM picked_episode GROUP BY ALL) p USING (episode_id, lag_bucket) ORDER BY s.episode_id, l.lag_bucket""")
        archive_members = rows("SELECT * FROM picked_archive ORDER BY canonical_id")
        episode_members = rows("SELECT c.* FROM picked_episode p JOIN candidates c USING (episode_id, lag_bucket, canonical_id) ORDER BY canonical_id, episode_id, event_id, lag_bucket")
        documents = rows("""SELECT n.canonical_id AS document_id, n.source_shard, n.file_row_number, n.input_sha256,
            CAST(n.dateTime AS VARCHAR) AS published_at_source FROM news n
            JOIN (SELECT canonical_id FROM picked_archive UNION SELECT canonical_id FROM picked_episode) p USING (canonical_id)
            WHERE n.document_id = n.canonical_id ORDER BY sha256(concat_ws('|', ?, 'run-order', n.canonical_id)), n.canonical_id""",
            [string(sampling["seed"])])
        (; documents, annual, episode_lags, archive_members, episode_members, refs)
    finally
        close(db)
    end
end

function load_selected_news(repo, root, plan, documents)
    archive = TOML.parsefile(joinpath(repo, plan["archive_manifest"]))
    files = Dict(f["path"] => f for f in archive["files"])
    shards = Dict{String,Vector{eltype(documents)}}()
    for document in documents
        push!(get!(() -> eltype(documents)[], shards, document["source_shard"]), document)
    end
    texts = Dict{String,String}()
    db = DuckDB.DB()
    try
        for (shard, selected) in shards
            lookup = Dict(d["file_row_number"] => d for d in selected)
            path = pinned_file(root, files[shard])
            row_ids = join(sort!(collect(keys(lookup))), ',')
            table = DuckDB.execute(db, """SELECT file_row_number,
                CASE WHEN title IS NOT NULL AND title<>'' THEN title || '\n\n' || text ELSE text END AS input_text
                FROM read_parquet(?, file_row_number=true) WHERE file_row_number IN ($row_ids)""", [path])
            for row in Tables.rows(table)
                document = lookup[row.file_row_number]
                text = row.input_text
                bytes2hex(sha256(text)) == document["input_sha256"] || error("Source text hash differs for $(document["document_id"])")
                texts[document["document_id"]] = text
            end
        end
    finally
        close(db)
    end
    length(texts) == length(documents) || error("Missing sampled Source text")
    texts
end

end
