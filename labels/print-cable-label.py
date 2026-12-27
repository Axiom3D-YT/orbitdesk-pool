"""Print 14x40 mm cable-flag labels on a Nelko P21 thermal printer over BLE."""

from __future__ import annotations

import argparse
import asyncio
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont
import bleak

DEFAULT_ADDR = "FE:32:C5:52:76:70"
CHAR_WRITE = "0000ff02-0000-1000-8000-00805f9b34fb"

WIDTH_PX = 96     # 12 mm printable width at 203 DPI (12 bytes/row)
HEIGHT_PX = 296   # ~37 mm printable length centered on 40 mm sticker


def load_font(size: int, heavy: bool = True) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    paths = (
        (r"C:\Windows\Fonts\ariblk.ttf", r"C:\Windows\Fonts\impact.ttf", r"C:\Windows\Fonts\arialbd.ttf")
        if heavy
        else (r"C:\Windows\Fonts\arialbd.ttf", r"C:\Windows\Fonts\seguisb.ttf")
    )
    for path in paths:
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            pass
    return ImageFont.load_default()


def build_label(text: str, font_size: int = 44) -> Image.Image:
    """Render a symmetric two-sided cable-flag label with midpoint fold ticks."""
    img = Image.new("L", (WIDTH_PX, HEIGHT_PX), 255)
    draw = ImageDraw.Draw(img)

    font_big = load_font(font_size, heavy=True)
    font_tiny = load_font(20, heavy=False)

    bbox = draw.textbbox((0, 0), text, font=font_big)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    tx = (WIDTH_PX - tw) // 2 - bbox[0]
    draw.text((tx, 42 - th // 2 - bbox[1]), text, fill=0, font=font_big)

    patch = Image.new("L", (WIDTH_PX, 84), 255)
    pdraw = ImageDraw.Draw(patch)
    pdraw.text((tx, 42 - th // 2 - bbox[1]), text, fill=0, font=font_big)
    img.paste(patch.rotate(180), (0, HEIGHT_PX - 84))

    mid_y = HEIGHT_PX // 2 - 4
    draw.line([(0, mid_y), (12, mid_y)], fill=0, width=2)
    draw.line([(WIDTH_PX - 13, mid_y), (WIDTH_PX - 1, mid_y)], fill=0, width=2)

    tb = draw.textbbox((0, 0), text, font=font_tiny)
    ttw, tth = tb[2] - tb[0], tb[3] - tb[1]
    tpatch = Image.new("L", (ttw + 8, tth + 8), 255)
    tdraw = ImageDraw.Draw(tpatch)
    tdraw.text((4 - tb[0], 4 - tb[1]), text, fill=0, font=font_tiny)
    trot = tpatch.rotate(90, expand=True)
    img.paste(trot, ((WIDTH_PX - trot.width) // 2, mid_y - trot.height // 2))

    # Hard threshold (no Floyd-Steinberg dithering) for solid black fills
    return img.point(lambda p: 0 if p < 140 else 255, "1")


def image_to_tspl_bitmap(img: Image.Image) -> bytes:
    """Encode a 1-bit Pillow image as a TSPL BITMAP print job."""
    w, h = img.size
    if w % 8 != 0:
        raise ValueError(f"Width must be a multiple of 8, got {w}")
    width_bytes = w // 8
    px = img.load()
    buf = bytearray()
    for y in range(h):
        for bx in range(width_bytes):
            byte_val = 0
            for bit in range(8):
                if px[bx * 8 + bit, y] != 0:
                    byte_val |= 1 << (7 - bit)
            buf.append(byte_val)
    header = (
        f"SIZE 14 mm,40 mm\r\n"
        f"GAP 3 mm,0 mm\r\n"
        f"DIRECTION 1\r\n"
        f"CLS\r\n"
        f"BITMAP 0,0,{width_bytes},{h},0,"
    ).encode("ascii")
    return header + bytes(buf) + b"\r\nPRINT 1,1\r\n"


async def print_labels(labels: list[str], addr: str, font_size: int, preview_dir: Path | None, dry_run: bool) -> None:
    payloads: list[tuple[str, bytes]] = []
    for text in labels:
        img = build_label(text, font_size=font_size)
        if preview_dir is not None:
            preview_dir.mkdir(parents=True, exist_ok=True)
            safe_name = "".join(c if c.isalnum() or c in "-_." else "_" for c in text)
            out = preview_dir / f"label-{safe_name}.png"
            img.convert("L").save(out)
            print(f"Saved preview: {out}")
        payloads.append((text, image_to_tspl_bitmap(img)))

    if dry_run:
        return

    async with bleak.BleakClient(addr, timeout=12.0) as client:
        for text, payload in payloads:
            print(f"Printing {text!r} ({len(payload)} bytes) to {addr}...")
            for i in range(0, len(payload), 100):
                await client.write_gatt_char(CHAR_WRITE, payload[i : i + 100], response=False)
                await asyncio.sleep(0.02)
            await asyncio.sleep(2.5)


def main() -> None:
    parser = argparse.ArgumentParser(description="Print 14x40 mm cable-flag labels on a Nelko P21 over BLE.")
    parser.add_argument("labels", nargs="+", help="Label text(s) to print, e.g. .61 .62 .51")
    parser.add_argument("--mac", default=DEFAULT_ADDR, help=f"P21 BLE MAC address (default: {DEFAULT_ADDR})")
    parser.add_argument("--font-size", type=int, default=44, help="Flag font size in pt (default: 44)")
    parser.add_argument("--preview-dir", type=Path, default=None, help="Optional directory to save PNG previews")
    parser.add_argument("--dry-run", action="store_true", help="Render previews only without printing")
    args = parser.parse_args()

    asyncio.run(print_labels(args.labels, args.mac, args.font_size, args.preview_dir, args.dry_run))


if __name__ == "__main__":
    main()
