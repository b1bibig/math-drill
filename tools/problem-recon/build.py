import re, sys
tpl, out, *frags = sys.argv[1:]
math = re.compile(r"\$\$.*?\$\$|\$[^$]*\$", re.S)
fix = lambda m: m.group(0).replace("<", r"\lt ").replace(">", r"\gt ")
parts = [math.sub(fix, open(f, encoding="utf-8").read()) for f in frags]
body = '\n<div style="break-before:page"></div>\n'.join(parts)
open(out, "w", encoding="utf-8").write(open(tpl, encoding="utf-8").read().replace("<!--CONTENT-->", body))
