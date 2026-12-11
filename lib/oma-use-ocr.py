#!/usr/bin/env python3
"""OCR text targeting for oma-use bg (FORK PATCH: 2).

Reads a PNG screenshot, runs tesseract in TSV mode and turns the raw word
boxes into words, lines and phrases with bounding boxes and centre
coordinates. Apps without an AT-SPI2 accessibility tree (GPUI apps such as
ShareX Rust) can still be targeted by the text they show on screen.

Only the standard library plus the tesseract binary is required; ImageMagick
is used opportunistically to invert dark screenshots so light-on-dark UIs
read as well as dark-on-light ones.
"""

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile

WORD_LEVEL = 5
DEFAULT_PSM = 11
FALLBACK_PSM = 6
DEFAULT_MIN_CONF = 30.0


# --------------------------------------------------------------------------- helpers

def png_size(path):
    """Return (width, height) of a PNG without third-party modules."""
    try:
        with open(path, "rb") as fh:
            head = fh.read(24)
        if len(head) < 24 or head[:8] != b"\x89PNG\r\n\x1a\n":
            return None
        if head[12:16] != b"IHDR":
            return None
        width, height = struct.unpack(">II", head[16:24])
        return int(width), int(height)
    except OSError:
        return None


def mean_luminance(path):
    """Approximate mean brightness in 0..1, or None when it cannot be measured."""
    magick = shutil.which("magick") or shutil.which("convert")
    if magick:
        try:
            out = subprocess.check_output(
                [magick, path, "-colorspace", "Gray", "-format", "%[fx:mean]", "info:"],
                stderr=subprocess.DEVNULL,
                text=True,
            ).strip()
            return float(out)
        except (subprocess.CalledProcessError, ValueError):
            return None
    try:
        from PIL import Image  # type: ignore

        with Image.open(path) as img:
            gray = img.convert("L")
            hist = gray.histogram()
            total = sum(hist)
            if not total:
                return None
            weighted = sum(idx * count for idx, count in enumerate(hist))
            return (weighted / total) / 255.0
    except Exception:
        return None


def invert_image(src, dst):
    """Write an inverted copy of src to dst. Returns True on success."""
    magick = shutil.which("magick") or shutil.which("convert")
    if magick:
        try:
            subprocess.check_call([magick, src, "-negate", dst], stderr=subprocess.DEVNULL)
            return os.path.exists(dst)
        except subprocess.CalledProcessError:
            pass
    try:
        from PIL import Image, ImageOps  # type: ignore

        with Image.open(src) as img:
            ImageOps.invert(img.convert("RGB")).save(dst)
        return os.path.exists(dst)
    except Exception:
        return False


def normalize(text):
    """Lowercase, strip punctuation and collapse whitespace."""
    text = text.replace("\u00a0", " ").lower()
    text = re.sub(r"[^0-9a-z\u00c0-\u024f\u0400-\u04ff\u4e00-\u9fff]+", " ", text)
    return " ".join(text.split())


def tesseract_tsv(image, psm):
    """Run tesseract and return its TSV rows as a list of dicts."""
    if not shutil.which("tesseract"):
        raise SystemExit("oma-use bg ocr: tesseract is required for OCR text targeting")
    cmd = ["tesseract", image, "stdout", "--psm", str(psm), "tsv"]
    try:
        out = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, text=True)
    except subprocess.CalledProcessError as exc:
        raise SystemExit(f"oma-use bg ocr: tesseract failed ({exc})")
    rows = []
    lines = out.splitlines()
    if not lines:
        return rows
    for line in lines[1:]:
        parts = line.split("\t")
        if len(parts) < 12:
            continue
        try:
            level = int(parts[0])
            left = int(parts[6])
            top = int(parts[7])
            width = int(parts[8])
            height = int(parts[9])
            conf = float(parts[10])
        except ValueError:
            continue
        text = parts[11].strip()
        if level != WORD_LEVEL or not text:
            continue
        rows.append({
            "text": text,
            "norm": normalize(text),
            "conf": conf,
            "block": int(parts[2]),
            "par": int(parts[3]),
            "line": int(parts[4]),
            "word": int(parts[5]),
            "box": [left, top, width, height],
            "cx": left + width // 2,
            "cy": top + height // 2,
        })
    return rows


def group_lines(words):
    """Group word rows into reading-order lines."""
    lines = {}
    order = []
    for w in words:
        key = (w["block"], w["par"], w["line"])
        if key not in lines:
            lines[key] = []
            order.append(key)
        lines[key].append(w)
    out = []
    for key in order:
        items = lines[key]
        left = min(i["box"][0] for i in items)
        top = min(i["box"][1] for i in items)
        right = max(i["box"][0] + i["box"][2] for i in items)
        bottom = max(i["box"][1] + i["box"][3] for i in items)
        out.append({
            "key": list(key),
            "words": items,
            "text": " ".join(i["text"] for i in items),
            "box": [left, top, right - left, bottom - top],
            "cx": (left + right) // 2,
            "cy": (top + bottom) // 2,
        })
    return out


def find_matches(words, query, substring=True):
    """Find words and phrases matching query. Returns a list of match dicts."""
    qnorm = normalize(query)
    matches = []
    if not qnorm:
        return matches

    for w in words:
        if w["norm"] == qnorm:
            matches.append({
                "match_type": "word",
                "text": w["text"],
                "query": query,
                "box": list(w["box"]),
                "cx": w["cx"],
                "cy": w["cy"],
                "conf": w["conf"],
                "words": [w["text"]],
                "line": list((w["block"], w["par"], w["line"])),
            })
        elif substring and qnorm in w["norm"]:
            matches.append({
                "match_type": "substring",
                "text": w["text"],
                "query": query,
                "box": list(w["box"]),
                "cx": w["cx"],
                "cy": w["cy"],
                "conf": w["conf"],
                "words": [w["text"]],
                "line": list((w["block"], w["par"], w["line"])),
            })

    # Multi-word phrases: consecutive words on the same line.
    if " " in qnorm:
        by_line = {}
        for w in words:
            by_line.setdefault((w["block"], w["par"], w["line"]), []).append(w)
        for key, items in by_line.items():
            items = sorted(items, key=lambda i: i["box"][0])
            for start in range(len(items)):
                joined = []
                for end in range(start, min(start + 8, len(items))):
                    joined.append(items[end]["norm"])
                    if " ".join(joined) == qnorm:
                        left = min(i["box"][0] for i in items[start:end + 1])
                        top = min(i["box"][1] for i in items[start:end + 1])
                        right = max(i["box"][0] + i["box"][2] for i in items[start:end + 1])
                        bottom = max(i["box"][1] + i["box"][3] for i in items[start:end + 1])
                        matches.append({
                            "match_type": "phrase",
                            "text": " ".join(i["text"] for i in items[start:end + 1]),
                            "query": query,
                            "box": [left, top, right - left, bottom - top],
                            "cx": (left + right) // 2,
                            "cy": (top + bottom) // 2,
                            "conf": min(i["conf"] for i in items[start:end + 1]),
                            "words": [i["text"] for i in items[start:end + 1]],
                            "line": list(key),
                        })
                        break

    tier = {"word": 0, "phrase": 1, "substring": 2}
    matches.sort(key=lambda m: (tier.get(m["match_type"], 3), m["box"][1], m["box"][0]))
    return matches


def ocr_image(path, psm=None, min_conf=DEFAULT_MIN_CONF, invert="auto"):
    """OCR one image. Returns a result dict."""
    if not os.path.isfile(path):
        raise SystemExit(f"oma-use bg ocr: image not found: {path}")

    used_invert = False
    work = path
    tmp = None
    try:
        if invert in ("auto", "always"):
            mean = mean_luminance(path)
            dark = mean is not None and mean < 0.5
            if invert == "always" or (invert == "auto" and dark):
                tmp = tempfile.NamedTemporaryFile(prefix="oma-ocr-inv-", suffix=".png", delete=False)
                tmp.close()
                if invert_image(path, tmp.name):
                    work = tmp.name
                    used_invert = True
                else:
                    work = path
    except Exception:
        work = path

    psm_used = psm
    words = []
    try:
        if psm_used is None:
            words = [w for w in tesseract_tsv(work, DEFAULT_PSM) if w["conf"] >= min_conf]
            if not words:
                words = [w for w in tesseract_tsv(work, FALLBACK_PSM) if w["conf"] >= min_conf]
                psm_used = FALLBACK_PSM
            else:
                psm_used = DEFAULT_PSM
        else:
            words = [w for w in tesseract_tsv(work, psm_used) if w["conf"] >= min_conf]
    finally:
        if tmp is not None and os.path.exists(tmp.name):
            try:
                os.unlink(tmp.name)
            except OSError:
                pass

    return {
        "image": path,
        "psm": psm_used,
        "inverted": used_invert,
        "size": list(png_size(path)) if png_size(path) else None,
        "words": words,
        "lines": group_lines(words),
    }


def main():
    ap = argparse.ArgumentParser(prog="oma-use-ocr")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_find = sub.add_parser("find", help="OCR an image and list matches for a query")
    p_find.add_argument("--image", required=True)
    p_find.add_argument("--query", default="")
    p_find.add_argument("--psm", type=int, default=None)
    p_find.add_argument("--min-conf", type=float, default=DEFAULT_MIN_CONF)
    p_find.add_argument("--invert", choices=["auto", "always", "never"], default="auto")
    p_find.add_argument("--no-substring", action="store_true")
    p_find.add_argument("--json", action="store_true")

    args = ap.parse_args()

    if args.cmd != "find":
        raise SystemExit(f"oma-use-ocr: unknown command {args.cmd}")

    result = ocr_image(args.image, psm=args.psm, min_conf=args.min_conf, invert=args.invert)
    matches = find_matches(result["words"], args.query, substring=not args.no_substring)

    if args.json:
        print(json.dumps({
            "image": result["image"],
            "size": result["size"],
            "psm": result["psm"],
            "inverted": result["inverted"],
            "query": args.query,
            "wordCount": len(result["words"]),
            "words": [{
                "text": w["text"],
                "conf": w["conf"],
                "box": w["box"],
                "cx": w["cx"],
                "cy": w["cy"],
            } for w in result["words"]],
            "matches": matches,
        }, indent=2))
        return

    if not matches:
        print("(no OCR match)")
        return
    for m in matches:
        box = m["box"]
        print(f'{m["text"]}\t({m["cx"]}, {m["cy"]})\tbox={box[0]},{box[1]} {box[2]}x{box[3]}\tconf={m["conf"]:.0f}\t{m["match_type"]}')


if __name__ == "__main__":
    main()
