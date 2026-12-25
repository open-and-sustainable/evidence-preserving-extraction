#!/usr/bin/env julia
include(joinpath(@__DIR__,"..","src","Pilot.jl"))

function main(args)
    if length(args)==4 && args[1]=="prepare"
        Pilot.prepare(Pilot.REPO,args[2],parse(UInt64,args[3]),args[4])
    elseif length(args) in (2,3) && args[1]=="run" && (length(args)==2 || args[3]=="--serial")
        Pilot.run_extraction(Pilot.REPO,args[2]; dual_gpu=length(args)==2)
    else
        error("Expected 'prepare NAME SEED PRIOR_IDS' or 'run NAME [--serial]'")
    end
end
abspath(PROGRAM_FILE)==(@__FILE__) && main(ARGS)
