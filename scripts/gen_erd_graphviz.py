#!/usr/bin/env python3
"""Строит ERD (SVG/PNG) прямо из каталога PostgreSQL через Graphviz.
Нужны: psql, dot (graphviz). Использование: scripts/gen_erd_graphviz.py [имя_бд] [выходной_префикс]
Это «скриншот» фактической схемы; docs/erd.puml — тот же ERD в виде PlantUML-исходника."""
import subprocess, sys, html

db  = sys.argv[1] if len(sys.argv) > 1 else "library_db"
out = sys.argv[2] if len(sys.argv) > 2 else "docs/erd"

def q(sql):
    r = subprocess.run(["psql", "-X", "-At", "-F", "\t", "-d", db, "-c", sql],
                       capture_output=True, text=True, check=True)
    return [l.split("\t") for l in r.stdout.splitlines() if l]

cols = q("""
SELECT c.relname, a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull,
       EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conrelid = c.oid AND k.contype = 'p' AND a.attnum = ANY (k.conkey)),
       EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conrelid = c.oid AND k.contype = 'f' AND a.attnum = ANY (k.conkey))
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
WHERE n.nspname = 'library' AND c.relkind = 'r'
ORDER BY c.relname, a.attnum""")
fks = q("""
SELECT cl.relname, cf.relname
FROM pg_constraint k
JOIN pg_class cl ON cl.oid = k.conrelid
JOIN pg_class cf ON cf.oid = k.confrelid
JOIN pg_namespace n ON n.oid = cl.relnamespace
WHERE k.contype = 'f' AND n.nspname = 'library'
ORDER BY 1, 2""")

tables = {}
for t, col, typ, nn, pk, fk in cols:
    tables.setdefault(t, []).append((col, typ, nn == "t", pk == "t", fk == "t"))

dot = ['digraph ERD {', '  rankdir=LR; splines=true; nodesep=0.35; ranksep=1.1;',
       '  node [shape=plain, fontname="DejaVu Sans", fontsize=10];',
       '  edge [color="#555555", arrowsize=0.7];',
       '  labelloc=t; fontsize=16; label="Библиотека: схема library (%d таблиц)";' % len(tables)]
for t, cs in tables.items():
    rows = [f'<TR><TD BGCOLOR="#2F5D8A" COLSPAN="2"><FONT COLOR="white"><B>{html.escape(t)}</B></FONT></TD></TR>']
    for col, typ, nn, pk, fk in cs:
        tag = "PK" if pk else ("FK" if fk else "")
        if pk and fk: tag = "PK,FK"
        name = f"<B>{html.escape(col)}</B>" if nn else html.escape(col)
        rows.append(f'<TR><TD ALIGN="LEFT">{name}</TD><TD ALIGN="LEFT"><FONT COLOR="#666666">{html.escape(typ)} {tag}</FONT></TD></TR>')
    dot.append(f'  {t} [label=<<TABLE BORDER="1" CELLBORDER="0" CELLSPACING="0" CELLPADDING="3" BGCOLOR="#FDFDFD">{"".join(rows)}</TABLE>>];')
for child, parent in fks:
    dot.append(f'  {child} -> {parent};')
dot.append('}')
open(out + ".dot", "w", encoding="utf-8").write("\n".join(dot))
for fmt in ("svg", "png"):
    subprocess.run(["dot", f"-T{fmt}", "-Gdpi=110", out + ".dot", "-o", f"{out}.{fmt}"], check=True)
print(f"ERD: {len(tables)} таблиц, {len(fks)} внешних ключей -> {out}.svg / {out}.png")
