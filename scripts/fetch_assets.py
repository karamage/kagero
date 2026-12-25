#!/usr/bin/env python3
"""Fetch the CC0 assets used by the gallery scenes from Poly Haven (https://polyhaven.com).

Only the Python standard library is used. Every file is verified against the
MD5 published by the Poly Haven API, and files that are already present and
intact are skipped, so the script can be re-run at any time.

    scripts/fetch_assets.py                     # everything the gallery needs
    scripts/fetch_assets.py --model lemon       # one extra model
    scripts/fetch_assets.py --hdri comfy_cafe   # one extra environment
"""
import argparse, concurrent.futures as cf, hashlib, json, pathlib, sys, urllib.request

API = "https://api.polyhaven.com/files/"
UA = {"User-Agent": "kagero-asset-fetch/1.0"}
ROOT = pathlib.Path(__file__).resolve().parent.parent / "Assets"

MODELS = {
    "chess_set": "4k", "marble_bust_01": "2k", "Camera_01": "2k", "tea_set_01": "2k",
    "food_pears_asian_01": "2k", "food_pomegranate_01": "2k", "lemon": "2k", "food_lime_01": "2k",
    "brass_goblets": "2k", "wooden_bowl_01": "2k", "vintage_pocket_watch": "4k",
    "ArmChair_01": "2k", "ceramic_vase_01": "2k", "WoodenTable_01": "2k", "potted_plant_01": "2k",
    # Landscapes
    "island_tree_01": "2k", "island_tree_02": "2k", "tree_small_02": "2k", "fir_sapling_medium": "1k",
    "rock_moss_set_01": "2k", "rock_moss_set_02": "2k", "fern_02": "2k", "celandine_01": "2k",
    "periwinkle_plant": "2k", "shrub_02": "2k",
}
HDRIS = {"lythwood_room": "4k", "comfy_cafe": "4k"}
TEXTURES = {
    "wood_table_001": "4k", "herringbone_parquet": "4k", "white_plaster_02": "2k",
    "rock_face_03": "4k", "river_small_rocks": "4k",
    "forrest_ground_01": "4k", "concrete_wall_008": "4k", "large_sandstone_blocks": "4k", "cobblestone_floor_08": "4k", "oak_veneer_01": "4k",
}


def get(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=120) as r:
        return r.read()


def intact(path, md5):
    return path.exists() and hashlib.md5(path.read_bytes()).hexdigest() == md5


def safe(base, rel):
    """The API supplies relative paths; never let one escape the asset folder."""
    p = (base / rel).resolve()
    if base.resolve() not in p.parents:
        raise ValueError(f"unsafe path from API: {rel}")
    return p


def download(job):
    url, path, md5 = job
    if not url.startswith("https://dl.polyhaven.org/"):
        raise ValueError(f"unexpected host: {url}")
    if intact(path, md5):
        return f"ok      {path.relative_to(ROOT)}"
    data = get(url)
    if hashlib.md5(data).hexdigest() != md5:
        raise IOError(f"checksum mismatch: {url}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return f"fetched {path.relative_to(ROOT)} ({len(data) / 1e6:.1f} MB)"


def pick(options, want):
    return options.get(want) or options[sorted(options, key=lambda k: int(k.rstrip("k")))[-1]]


def jobs(kind, name, res):
    info = json.loads(get(API + name))
    if kind == "model":
        base, f = ROOT / "models" / name, pick(info["gltf"], res)["gltf"]
        yield f["url"], safe(base, f"{name}.gltf"), f["md5"]
        for rel, inc in f["include"].items():
            yield inc["url"], safe(base, rel), inc["md5"]
    elif kind == "hdri":
        f = pick(info["hdri"], res)["hdr"]
        yield f["url"], safe(ROOT / "hdris", f"{name}.hdr"), f["md5"]
    else:
        for channel, out in (("Diffuse", "diff"), ("nor_gl", "nor"), ("Rough", "rough")):
            if channel in info:
                f = pick(info[channel], res)["jpg"]
                yield f["url"], safe(ROOT / "textures", f"{name}_{out}.jpg"), f["md5"]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", action="append", default=[])
    ap.add_argument("--hdri", action="append", default=[])
    ap.add_argument("--texture", action="append", default=[])
    ap.add_argument("--res", default="2k")
    a = ap.parse_args()
    want = [(k, n, a.res) for k, l in (("model", a.model), ("hdri", a.hdri), ("texture", a.texture)) for n in l]
    if not want:
        want = [(k, n, r) for k, d in (("model", MODELS), ("hdri", HDRIS), ("texture", TEXTURES)) for n, r in d.items()]
    failed = 0
    with cf.ThreadPoolExecutor(6) as ex:
        listed = {ex.submit(lambda w: list(jobs(*w)), w): w for w in want}
        pending = {}
        for fut in cf.as_completed(listed):
            try:
                for j in fut.result():
                    pending[ex.submit(download, j)] = j
            except Exception as e:
                failed += 1
                print(f"FAILED  {listed[fut][1]}: {e!r}", file=sys.stderr)
        for fut in cf.as_completed(pending):
            try:
                print(fut.result(), flush=True)
            except Exception as e:
                failed += 1
                print(f"FAILED  {pending[fut][0]}: {e!r}", file=sys.stderr)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
