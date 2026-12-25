# Exploratory random-intercept likelihood, integrated separately for each
# article. Adaptive Gauss-Hermite nodes follow the posterior mode and curvature.
using LinearAlgebra
using SpecialFunctions: loggamma, digamma

function hermite(n)
    d = eigen(SymTridiagonal(zeros(n),sqrt.(Float64.(1:n-1))))
    (d.values,log.(d.vectors[1,:].^2))
end
const QUADRATURE = hermite(15)
logistic(x) = x>=0 ? inv(1+exp(-x)) : exp(x)/(1+exp(x))
softplus(x) = max(0,x)+log1p(exp(-abs(x)))

function trend_likelihood(θ, X, y, weights, gamma; nodes=QUADRATURE)
    p = size(X,2)
    σ = exp(θ[p+1])
    shape = gamma ? exp(θ[p+2]) : 1.0
    bad = (Inf,zeros(length(θ)))
    1e-5 < σ < 30 && 1e-4 < shape < 1e7 || return bad
    η = X * θ[1:p]
    all(isfinite,η) && maximum(abs,η)<60 || return bad
    variance = σ^2
    constpart = gamma ? shape*log(shape)-loggamma(shape) : 0.0
    shapegrad = gamma ? log(shape)+1-digamma(shape) : 0.0
    ll = 0.0
    dη = zeros(length(η))
    dscale = dshape = 0.0
    z, logw = nodes
    values = similar(z)
    offsets = similar(z)
    for i in axes(y,1)
        mode = 0.0
        curvature = 0.0
        for iter in 1:60
            g, curvature = -mode/variance, inv(variance)
            for j in eachindex(η)
                x = η[j]+mode
                if gamma
                    r = y[i,j]*exp(-x)
                    g += shape*(r-1)
                    curvature += shape*r
                else
                    μ = logistic(x)
                    g += y[i,j]-μ
                    curvature += μ*(1-μ)
                end
            end
            step = clamp(g/curvature,-2.0,2.0)
            mode += step
            abs(step)<1e-10 && break
            iter==60 && return bad
        end
        scale = inv(sqrt(curvature))
        for k in eachindex(z)
            b = offsets[k] = mode+scale*z[k]
            val = logw[k]+log(scale/σ)+(z[k]^2-b^2/variance)/2
            for j in eachindex(η)
                x = η[j]+b
                t = y[i,j]
                val += gamma ? constpart+(shape-1)*log(t)-shape*(x+t*exp(-x)) :
                               t*x-softplus(x)
            end
            values[k] = val
        end
        top = maximum(values)
        normalizer = top+log(sum(v->exp(v-top),values))
        isfinite(normalizer) || return bad
        ll += weights[i]*normalizer
        # Differentiate the integrated density via posterior expectations.
        for k in eachindex(z)
            b = offsets[k]
            w = weights[i]*exp(values[k]-normalizer)
            dscale += w*(b^2/variance-1)
            for j in eachindex(η)
                x,t = η[j]+b,y[i,j]
                if gamma
                    r = t*exp(-x)
                    dη[j] += w*shape*(r-1)
                    dshape += w*shape*(shapegrad+log(t)-x-r)
                else
                    dη[j] += w*(t-logistic(x))
                end
            end
        end
    end
    g = [X'*dη;dscale]
    gamma && push!(g,dshape)
    -ll,-g
end

# BFGS with backtracking. Singular fits, separation, and sensitivity to
# numerical integration all trigger the paired-only fallback.
function trend_fit(X,y,w,gamma)
    p = size(X,2)
    μ = vec(mean(y;dims=1))
    initial = gamma ? log.(μ) : log.(μ ./ (1 .- μ))
    θ = [X\initial; log(0.5)]
    gamma && push!(θ,log(5.0))
    n = length(θ)
    H = Matrix{Float64}(I,n,n)
    f,g = trend_likelihood(θ,X,y,w,gamma)
    for iteration in 1:160
        isfinite(f) && all(isfinite,g) || return nothing
        if norm(g,Inf)<1e-5
            θ[p+1] > log(0.001) && maximum(abs,X*θ[1:p])<40 || return nothing
            other,score = trend_likelihood(θ,X,y,w,gamma;nodes=hermite(31))
            abs(other-f)<1e-4 && norm(score,Inf)<1e-3 || return nothing
            return (; coefficients=θ[1:p], intercept_sd=exp(θ[p+1]),
                    shape=gamma ? exp(θ[p+2]) : nothing, iterations=iteration)
        end
        direction = -H*g
        dot(direction,g)<0 || return nothing
        step = 1.0
        while true
            trial = θ+step*direction
            next,gradient = trend_likelihood(trial,X,y,w,gamma)
            if next <= f+1e-4*step*dot(g,direction)
                s,t = trial-θ,gradient-g
                if dot(s,t)>1e-14
                    ρ = 1/dot(s,t)
                    A = I-ρ*s*t'
                    H = A*H*A'+ρ*s*s'
                end
                θ,f,g = trial,next,gradient
                break
            end
            step /= 2
            step>1e-10 || return nothing
        end
    end
    nothing
end

function precision_trend(groups, settings, key, name; degree=2)
    degree in (1,2) || error("Expected a linear or quadratic trend")
    gamma = name in ("seconds","peak_mib")
    panels = [get(groups,key(s),Group()) for s in settings]
    ids = sort!(collect(intersect(map(keys,panels)...)))
    valid(r) = !isnothing(outcome(r,name)) && (!gamma || (responded(r) && outcome(r,name)>0))
    filter!(id->all(p->valid(p[id]),panels),ids)
    n = length(ids)
    fallback(reason) = (; outcome=name,degree,n,status="paired_only",reason)
    n>=3 || return fallback("insufficient_articles")
    windows = sort!(unique([s["window"] for s in settings]))
    first(windows)==16384 || return fallback("missing_baseline")
    bits = [get(s,"bits_per_weight",nothing) for s in settings]
    any(isnothing,bits) && return fallback("unknown_bits")
    anchor = findfirst(s->s["window"]==16384 && s["format"]=="Q4_K_M",settings)
    isnothing(anchor) && return fallback("missing_Q4")
    centered = Float64.(bits) .- bits[anchor]
    X = zeros(length(settings),3length(windows))
    for (j,s) in enumerate(settings)
        x = centered[j]
        X[j,1:3] .= (1,x,x^2)
        k = findfirst(==(s["window"]),windows)
        k>1 && (X[j,3k-2:3k] .= (1,x,x^2))
    end
    rank(X)==size(X,2) || return fallback("insufficient_precision_levels")
    degree==1 && (X = X[:,[i for i in axes(X,2) if i%3!=0]])
    y = Float64[outcome(p[id],name) for id in ids,p in panels]
    if !gamma
        y ./= 100
        all(v->v==1 || v==0,y) || return fallback("unsupported_outcome")
        any(allequal,eachcol(y)) && return fallback("separation_or_constant_cell")
    end
    weights = [maximum(weight(p[id]) for p in panels) for id in ids]
    fit = trend_fit(X,y,weights/sum(weights),gamma)
    isnothing(fit) && return fallback("unstable_fit")
    linear = X*fit.coefficients
    predictions = gamma ? exp.(linear) : logistic.(linear)
    (; outcome=name, degree, n, status="fitted", family=gamma ? "gamma_log" : "binomial_logit",
       windows, center=bits[anchor], fit..., conditional_at_zero=[
           (; condition=s["condition"], estimate=predictions[j]) for (j,s) in enumerate(settings)])
end
