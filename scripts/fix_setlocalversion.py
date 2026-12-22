#!/usr/bin/env python3
"""fix_setlocalversion.py -- restore the '+' suffix logic in scripts/setlocalversion.

The base tree deleted the `res="$res${scm:++}"` line (to drop the '+' from its
own version string). The stock OxygenOS kernel is '4.19.157-perf+' (the '+' comes
from the Android common setlocalversion logic), so the line is restored and a
`.scmversion` file holding '+' feeds it.

usage: fix_setlocalversion.py <path/to/scripts/setlocalversion>
"""
import sys

p = sys.argv[1]
lines = open(p).read().split("\n")
i = next(n for n, l in enumerate(lines) if l.strip() == "scm=$(scm_version --short)")
if 'res="$res${scm:++}"' not in lines[i + 1]:
    lines.insert(i + 1, '\t\tres="$res${scm:++}"')
open(p, "w").write("\n".join(lines))
print("setlocalversion: '+' suffix logic restored")
