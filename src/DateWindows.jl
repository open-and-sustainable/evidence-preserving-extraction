module DateWindows

# The frozen comparison driver still names this historical entry point.
# Fail explicitly rather than installing an external runtime or replacing v4
# with the scientifically different Julia v5 date policy under the same label.
error("date_rules v4 is a retired external-library policy. Use DateReader with a versioned v5 Julia configuration for a new comparison. Historical v4 results and manifests are retained unchanged.")

end
