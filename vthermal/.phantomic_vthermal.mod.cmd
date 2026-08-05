savedcmd_phantomic_vthermal.mod := printf '%s\n'   phantomic_vthermal.o | awk '!x[$$0]++ { print("./"$$0) }' > phantomic_vthermal.mod
