include(joinpath(@__DIR__,"..","src","DateReader.jl"))
using .DateReader
@testset "Julia date reader (date_rules v5, link proposals v9)" begin
    table=load_date_table(joinpath(@__DIR__,"..","config","date-rules","english-v1.toml"))
    pub="2006-07-26T05:00:00"   # a Wednesday
    r(raw;p=pub)=resolve_date_v5(raw,p,table)
    w(raw;p=pub)=r(raw;p)["interval"]
    day(y,m,d)=(Date(y,m,d),Date(y,m,d))
    # The cases of the v4 (dateparser) tests give the same intervals.
    @test w(nothing)==(Date(2006,7,19),Date(2006,7,26))                     # unstated: publication window
    @test w("Tuesday")==day(2006,7,25)
    @test w("late Tuesday")==day(2006,7,25)                                 # date found inside the phrase
    @test w("June 26")==day(2006,6,26)
    @test w("Oct. 28")==day(2005,10,28)                                     # past preferred
    @test w("February")==(Date(2006,2,1),Date(2006,2,28))                   # month period
    @test w("this month")==(Date(2006,7,1),Date(2006,7,26))                 # capped at publication
    @test w("last week")==(Date(2006,7,17),Date(2006,7,23))                 # week period
    @test w("1980")==(Date(1980,1,1),Date(1980,12,31))                      # year period: history stays history
    for raw in ("a week later","last summer","the Christmas freeze","three weeks after","the next day","a day after Wednesday")
        @test isnothing(w(raw))                                             # relative to another event, or unreadable
    end
    # Weekdays: one to seven days before publication.
    @test w("Wednesday")==day(2006,7,19)
    @test w("last Wednesday")==day(2006,7,19)
    @test w("Sunday night")==day(2006,7,23)
    @test w("nightfall Saturday")==day(2006,7,22)
    @test w("Monday, July 24")==day(2006,7,24)                              # weekday agrees with the date
    @test isnothing(w("Tuesday, July 24"))                                  # weekday contradicts the date
    @test isnothing(w("Monday and Tuesday"))                                # several dates must agree
    @test isnothing(w("between 1995 and 1997"))
    # Explicit dates, years and periods.
    @test w("March 25, 1911")==day(1911,3,25)
    @test w("26 June")==day(2006,6,26)
    @test w("July 4th")==day(2006,7,4)
    @test w("June 1998")==(Date(1998,6,1),Date(1998,6,30))
    @test w("July")==(Date(2006,7,1),Date(2006,7,26))                       # current month, capped
    @test w("last year")==(Date(2005,1,1),Date(2005,12,31))
    @test w("earlier this year")==(Date(2006,1,1),Date(2006,7,26))
    @test w("this week")==(Date(2006,7,24),Date(2006,7,26))
    @test w("yesterday")==day(2006,7,25)
    @test w("last night")==day(2006,7,25)
    @test w("this morning")==day(2006,7,26)
    @test w("three days ago")==day(2006,7,23)
    @test w("two weeks ago")==(Date(2006,7,10),Date(2006,7,16))
    @test w("over the last two weeks")==(Date(2006,7,12),Date(2006,7,26))   # span up to publication
    @test w("the past three days")==(Date(2006,7,23),Date(2006,7,26))
    # Deliberate differences from v4.
    @test w("last July")==(Date(2005,7,1),Date(2005,7,31))                  # the July before the current one
    @test w("last July";p="2006-11-02")==(Date(2006,7,1),Date(2006,7,31))
    @test w("midafternoon")==(Date(2006,7,19),Date(2006,7,26))              # time of day only: no date stated
    @test w("just after 6 a.m.")==(Date(2006,7,19),Date(2006,7,26))
    @test r("about 1 p.m.")["status"]=="time_of_day_only_publication_window"
    # Unreadable or after publication.
    for raw in ("12/25/05","1997-98","the 1990s","last weekend","each year","Eight days","two-day","2007")
        @test isnothing(w(raw))
    end
    @test w("August 2")==day(2005,8,2)                                      # no year: most recent past date
    @test r("2007")["status"]=="resolved_after_publication_unresolved"
    @test r("Monday";p=nothing)["status"]=="no_publication_anchor"
end
