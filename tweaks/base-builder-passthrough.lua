--Non-blocking base builder
for _, name in pairs({ 'armrespawn', 'correspawn', 'legnanotcbase' }) do
    if UnitDefs[name] then
        UnitDefs[name].blocking = false
    end
end
