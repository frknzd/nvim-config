local c = require("groove.palette")
local t = {}
for mode, role in pairs({normal="focus",insert="success",visual="keyword",replace="error",command="warning",terminal="path",inactive="fg_faint"}) do
 t[mode] = {a={fg=c.bg,bg=c[role],gui="bold"}, b={fg=c.fg_muted,bg=c.bg0}, c={fg=c.fg_muted,bg=c.bg0}}
end
return t
