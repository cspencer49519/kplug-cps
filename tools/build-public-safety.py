#!/usr/bin/env python3
"""Builds the public safety index the app ships with, from public-domain government data:

- the FCC's weekly ULS licence file for private land mobile, l_LMpriv.zip
  (https://data.fcc.gov/download/pub/uls/complete/l_LMpriv.zip), and
- the Census Bureau's ZIP code (ZCTA) and place gazetteers, e.g. 2025_Gaz_zcta_national.zip and
  2025_Gaz_place_national.zip (https://www2.census.gov/geo/docs/maps-data/data/gazetteer/).

    tools/build-public-safety.py l_LMpriv.zip 2025_Gaz_zcta_national.zip 2025_Gaz_place_national.zip app/data

It keeps active, unexpired Public Safety Pool (PW) licences, their base and repeater transmitters (station classes FB*)
and mobile-only frequencies, in the DM-32UV's bands (136-174 and 400-480 MHz). Both outputs are UTF-8 text compressed
with raw DEFLATE, which the app reads with NSData.decompressed(using: .zlib).

public-safety.dat, tab-separated:
    # source line
    A  name  category                       one per licensee, numbered from 0 in order
    S  Hz  lat  lon  agency  mode  class  call sign
category: F fire, P police, E EMS, G local government, O other public safety
mode: N narrow FM, W wide FM, P P25, D DMR, X NXDN 4800, Y NXDN 9600, ? other digital
class: B base or repeater, M mobile only
lat and lon in 1/10000 degree.

zip-codes.dat: one "ZIP lat lon" line per ZIP code, lat and lon in 1/10000 degree.

places.dat: one "ST lat lon name" line per city, town or census place, for placing repeaters that a directory lists by
city: the state's postal code, lat and lon in 1/10000 degree, and the name without its kind ("Denver", not "Denver city").
"""
import io, re, sys, zipfile, zlib
from datetime import date, datetime

BANDS = ((136_000_000, 174_000_000), (400_000_000, 480_000_000))  # Hz

def rows(z, name):
    with z.open(name) as f:
        for line in io.TextIOWrapper(f, encoding="latin-1", newline=""):
            yield line.rstrip("\r\n").split("|")

FIRE = re.compile(r"\bFIRE\b|FORESTRY|\bF\.?P\.?D\b|\bV\.?F\.?D\b|\bFIRE ?(DIST|PROT|DEPT|CO\b)|\bESD\b|EMERGENCY SERVICES DIST")
EMS = re.compile(r"AMBULANCE|\bE\.?M\.?S\b|MEDICAL|PARAMEDIC|RESCUE|FIRST AID|HOSPITAL|HEALTH|LIFE ?FLIGHT|CARE ?FLIGHT")
POLICE = re.compile(r"POLICE|SHERIFF|PATROL|CONSTABLE|MARSHAL|LAW ENFORCEMENT|CORRECTION|PUBLIC SAFETY|DETENTION|JAIL\b|PRISON|PROBATION|GAME (AND|&) FISH|WILDLIFE")
GOV = re.compile(r"\bCITY\b|COUNTY|\bTOWN\b|VILLAGE|TOWNSHIP|BOROUGH|PARISH|\bSTATE OF\b|COMMONWEALTH|\bTWP\b|\bBORO\b|MUNICIPAL|EMERGENCY (MANAGEMENT|COMMUNICATIONS)|\b911\b|\bE ?911\b|DISPATCH")

def category(name):
    n = name.upper()
    for c, rx in (("F", FIRE), ("E", EMS), ("P", POLICE), ("G", GOV)):
        if rx.search(n):
            return c
    return "O"

def mode(codes):
    """The mode a receiver should use: analog when the frequency has any analog voice emission."""
    if any(c.endswith("F3E") for c in codes):
        wide = any(c[:4] in ("20K0", "16K0", "16K4", "15K0") and c.endswith("F3E") for c in codes)
        return "W" if wide else "N"
    for prefix, m in (("8K10F1E", "P"), ("8K10F1D", "P"), ("7K60FX", "D"), ("4K00F1", "X"), ("4K00F2", "X"), ("8K30F1", "Y"), ("8K30F7", "Y")):
        if any(c.startswith(prefix) for c in codes):
            return m
    return "?"

def deg(d, m, s, hemi):
    try:
        v = float(d) + float(m or 0) / 60 + float(s or 0) / 3600
    except ValueError:
        return None
    return -v if hemi in ("S", "W") else v

def main(uls, gaz, place, out):
    z = zipfile.ZipFile(uls)
    stamp = next(l for l in z.read("counts").decode().splitlines() if "Creation" in l).split(":", 1)[1].strip()
    made = datetime.strptime(re.sub(r" [A-Z]{3,4} ", " ", stamp), "%a %b %d %H:%M:%S %Y").date()

    keep = set()
    for r in rows(z, "HD.dat"):
        if len(r) > 8 and r[6] == "PW" and r[5] == "A":
            try:
                if r[8] and datetime.strptime(r[8], "%m/%d/%Y").date() < made:
                    continue
            except ValueError:
                pass
            keep.add(r[1])
    names = {}
    for r in rows(z, "EN.dat"):
        if r[1] in keep and r[5] == "L":
            names[r[1]] = re.sub(r"\s+", " ", r[7]).strip()
    sites = {}
    for r in rows(z, "LO.dat"):
        if r[1] in keep and len(r) > 26:
            lat, lon = deg(r[19], r[20], r[21], r[22]), deg(r[23], r[24], r[25], r[26])
            if lat is not None and lon is not None:
                sites[(r[1], r[8])] = (lat, lon)
    emissions = {}
    for r in rows(z, "EM.dat"):
        if r[1] in keep:
            emissions.setdefault((r[1], r[5], r[6], r[7]), set()).add(r[9].strip().upper())

    found = {}
    for r in rows(z, "FR.dat"):
        if r[1] not in keep or len(r) < 11:
            continue
        try:
            hz = round(float(r[10]) * 1e6)
        except ValueError:
            continue
        if not any(lo <= hz <= hi for lo, hi in BANDS):
            continue
        cls = r[8].strip().upper()
        kind = "B" if cls.startswith("FB") else "M" if cls.startswith("MO") else None
        site = sites.get((r[1], r[6]))
        if not kind or not site or r[1] not in names:
            continue
        key = (r[1], hz, round(site[0], 4), round(site[1], 4))
        m = mode(emissions.get((r[1], r[6], r[7], r[10]), ()))
        old = found.get(key)
        if not old or (old[1] == "M" and kind == "B"):
            found[key] = (m, kind, r[4])

    agencies, out_rows = {}, []
    for (usi, hz, lat, lon), (m, kind, call) in sorted(found.items(), key=lambda x: (names[x[0][0]], x[0][1])):
        if usi not in agencies:
            agencies[usi] = len(agencies)
        out_rows.append(f"S\t{hz}\t{round(lat * 1e4)}\t{round(lon * 1e4)}\t{agencies[usi]}\t{m}\t{kind}\t{call}")
    text = [f"# FCC ULS l_LMpriv.zip of {made.isoformat()}, Public Safety Pool licences"]
    text += [f"A\t{names[u]}\t{category(names[u])}" for u in agencies]
    text += out_rows
    deflate(out + "/public-safety.dat", "\n".join(text) + "\n")

    g = zipfile.ZipFile(gaz)
    name = next(n for n in g.namelist() if n.endswith(".txt"))
    lines = g.read(name).decode("utf-8").splitlines()
    head = lines[0].split("|")
    i, la, lo = head.index("GEOID"), head.index("INTPTLAT"), head.index(head[-1] if head[-1].strip() == "INTPTLONG" else "INTPTLONG")
    zips = [f"{r[i]} {round(float(r[la]) * 1e4)} {round(float(r[lo].strip()) * 1e4)}" for r in (l.split("|") for l in lines[1:]) if r[i]]
    deflate(out + "/zip-codes.dat", f"# Census {name}\n" + "\n".join(zips) + "\n")

    p = zipfile.ZipFile(place)
    pname = next(n for n in p.namelist() if n.endswith(".txt"))
    lines = p.read(pname).decode("utf-8").splitlines()
    head = [h.strip() for h in lines[0].split("|")]
    st, nm, la, lo = (head.index(k) for k in ("USPS", "NAME", "INTPTLAT", "INTPTLONG"))
    places = []
    for row in (l.split("|") for l in lines[1:]):
        name = re.sub(r"\s+(CDP|[a-z][a-z ()-]*)$", "", row[nm].strip())
        places.append(f"{row[st]} {round(float(row[la]) * 1e4)} {round(float(row[lo].strip()) * 1e4)} {name}")
    deflate(out + "/places.dat", f"# Census {pname}\n" + "\n".join(places) + "\n")
    print(f"{len(agencies)} licensees, {len(out_rows)} transmitters, {len(zips)} ZIP codes, {len(places)} places, FCC data of {made}")

def deflate(path, text):
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    data = c.compress(text.encode("utf-8")) + c.flush()
    open(path, "wb").write(data)
    print(path, len(text) // 1024, "KB ->", len(data) // 1024, "KB")

if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(*sys.argv[1:])
