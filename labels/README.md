# Nelko P21 Cable Labels

Prints `14×40 mm` two-sided cable-flag labels directly to a **Nelko P21** thermal printer over BLE GATT (`0000ff02`), bypassing Windows Classic Bluetooth pairing.

## Usage

Requires [`uv`](https://docs.astral.sh/uv/) (downloads `bleak` and `pillow` on demand):

```powershell
# Print a single label
uv run --with bleak --with pillow python labels/print-cable-label.py .61

# Print a batch of IP suffixes
uv run --with bleak --with pillow python labels/print-cable-label.py .51 .55 .61 .62 .67

# Preview without printing
uv run --with bleak --with pillow python labels/print-cable-label.py .61 --preview-dir .tmp/labels --dry-run
```

## Options

- `--mac`: P21 BLE address (default: `FE:32:C5:52:76:70`)
- `--font-size`: Flag font size in pt (default: `44`)
- `--preview-dir`: Save 1-bit PNG previews
- `--dry-run`: Generate previews without sending to the printer
