module CommonsWireArticles

using Dates, Logging, Parquet2, Tables
export foreach_commonswire_article

# Parquet2 0.2.37 does not handle absent metadata on a nested parent column.
# The article's scalar text, date, source, URL and license columns remain readable.
Parquet2.thriftget(::Nothing, ::Symbol, default) = default

function foreach_commonswire_article(callback, base; first_year=2005, last_year=2025)
    first_year <= last_year || error("Invalid year interval")
    paths = sort!(filter(p -> endswith(p, ".parquet"),
        [joinpath(root, file) for (root, _, files) in walkdir(joinpath(base, "data")) for file in files]))
    isempty(paths) && error("No CommonsWire Parquet files in $base")
    count = 0
    with_logger(SimpleLogger(devnull, Logging.Error)) do
        for path in paths
            for row in Tables.rows(Parquet2.Dataset(path))
                day = Date(string(row.published_at)[1:10])
                first_year <= Dates.year(day) <= last_year || continue
                text = String(row.text)
                isempty(strip(text)) && continue
                callback((id=String(row.id), date=day, source=String(row.source_id),
                    text=text, url=String(row.url), license=String(row.license)))
                count += 1
            end
        end
    end
    count
end

end
