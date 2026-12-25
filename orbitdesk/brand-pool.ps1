#!/usr/bin/env pwsh
#Requires -Version 7.0
[CmdletBinding()]
param(
  [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProductName = "OrbitDesk Pool"
$OrgName = "Axiom3D-YT"
$AppId = "io.axiom3d.orbitdesk.pool"
$ForkRepoUrl = "https://github.com/Axiom3D-YT/orbitdesk-pool"
$ForkReleasesUrl = "$ForkRepoUrl/releases"
$ForkIssuesUrl = "$ForkRepoUrl/issues/new"
$UnofficialAttribution = "Unofficial fork by $OrgName based on the T3 Code source code. Not affiliated with, endorsed by, or maintained by T3 Tools, Inc."

$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Resolve-RepoPath {
  param([Parameter(Mandatory)][string]$RelativePath)
  return Join-Path $RepoRoot ($RelativePath -replace '/', [IO.Path]::DirectorySeparatorChar)
}

function Read-Utf8File {
  param([Parameter(Mandatory)][string]$RelativePath)
  $fullPath = Resolve-RepoPath $RelativePath
  if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
    throw "Expected file not found: $RelativePath ($fullPath)"
  }
  return [IO.File]::ReadAllText($fullPath, $Utf8NoBom)
}

function Write-Utf8File {
  param(
    [Parameter(Mandatory)][string]$RelativePath,
    [Parameter(Mandatory)][string]$Content
  )
  $fullPath = Resolve-RepoPath $RelativePath
  $parent = Split-Path -Parent $fullPath
  if ($parent -and -not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
  }
  [IO.File]::WriteAllText($fullPath, $Content, $Utf8NoBom)
}

function Replace-Exact {
  param(
    [Parameter(Mandatory)][string]$Text,
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][string]$Replacement,
    [Parameter(Mandatory)][string]$Context
  )
  $usesCrLf = $Text.Contains("`r`n")
  $normText = $Text.Replace("`r`n", "`n")
  $normTarget = $Target.Replace("`r`n", "`n")
  $normReplacement = $Replacement.Replace("`r`n", "`n")
  if ($normText.Contains($normReplacement)) {
    return $Text
  }
  if (-not $normText.Contains($normTarget)) {
    throw "Expected target snippet not found in $Context`: $Target"
  }
  $result = $normText.Replace($normTarget, $normReplacement)
  if ($usesCrLf) {
    $result = $result.Replace("`n", "`r`n")
  }
  return $result
}

function Edit-RepoFile {
  param(
    [Parameter(Mandatory)][string]$RelativePath,
    [Parameter(Mandatory)][scriptblock]$Transform
  )
  $original = Read-Utf8File $RelativePath
  $updated = & $Transform $original
  if ($updated -ne $original) {
    Write-Utf8File -RelativePath $RelativePath -Content $updated
  }
}

Write-Host "[brand-pool] Rebranding checkout at $RepoRoot for $ProductName ($AppId)..."

# 1. Verify required inputs produced by branding agent & Node runtime
$BrandingSvgRel = "branding/orbit.svg"
$BrandingPngRel = "branding/orbit.png"
$BrandingIcoRel = "branding/orbit.ico"
foreach ($required in @($BrandingSvgRel, $BrandingPngRel, $BrandingIcoRel)) {
  $path = Resolve-RepoPath $required
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
    throw "Required branding asset missing: $required ($path)"
  }
}
$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
if (-not $nodeCmd) {
  throw "Node.js ('node') is required in PATH to generate resized PNG brand assets."
}

# 2. Generate & install icon/logo assets from branding/orbit.{svg,png,ico}
$tempNodeScript = Join-Path ([IO.Path]::GetTempPath()) ("brand-pool-assets-" + [Guid]::NewGuid().ToString("N") + ".mjs")
try {
  $nodeScript = @'
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";

const repoRoot = process.argv[2];
const svgSrc = path.join(repoRoot, "branding", "orbit.svg");
const pngSrc = path.join(repoRoot, "branding", "orbit.png");
const icoSrc = path.join(repoRoot, "branding", "orbit.ico");

const PNG_SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

const crcTable = new Uint32Array(256);
for (let n = 0; n < 256; n += 1) {
  let c = n;
  for (let k = 0; k < 8; k += 1) {
    c = (c & 1) !== 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  }
  crcTable[n] = c >>> 0;
}

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i += 1) {
    c = crcTable[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function makeChunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const typeBuf = Buffer.from(type, "ascii");
  const crcBuf = Buffer.alloc(4);
  crcBuf.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])), 0);
  return Buffer.concat([len, typeBuf, data, crcBuf]);
}

function paeth(a, b, c) {
  const p = a + b - c;
  const pa = Math.abs(p - a);
  const pb = Math.abs(p - b);
  const pc = Math.abs(p - c);
  if (pa <= pb && pa <= pc) return a;
  if (pb <= pc) return b;
  return c;
}

function unfilterScanlines(raw, width, height, bpp, stride) {
  const out = Buffer.alloc(height * stride);
  let srcOff = 0;
  for (let y = 0; y < height; y += 1) {
    const filter = raw[srcOff++];
    const rowOff = y * stride;
    const prevOff = (y - 1) * stride;
    for (let x = 0; x < stride; x += 1) {
      const val = raw[srcOff++];
      const a = x >= bpp ? out[rowOff + x - bpp] : 0;
      const b = y > 0 ? out[prevOff + x] : 0;
      const c = y > 0 && x >= bpp ? out[prevOff + x - bpp] : 0;
      let recon = val;
      if (filter === 1) recon = (val + a) & 0xff;
      else if (filter === 2) recon = (val + b) & 0xff;
      else if (filter === 3) recon = (val + ((a + b) >> 1)) & 0xff;
      else if (filter === 4) recon = (val + paeth(a, b, c)) & 0xff;
      else if (filter !== 0) throw new Error(`Unsupported PNG filter ${filter}`);
      out[rowOff + x] = recon;
    }
  }
  return { data: out, consumed: srcOff };
}

function decodePng(buf) {
  if (buf.length < 24 || !buf.subarray(0, 8).equals(PNG_SIG)) {
    throw new Error("branding/orbit.png is not a valid PNG file.");
  }
  let pos = 8;
  let width = 0;
  let height = 0;
  let bitDepth = 0;
  let colorType = 0;
  let interlace = 0;
  let plte = null;
  let trns = null;
  const idatParts = [];

  while (pos + 8 <= buf.length) {
    const len = buf.readUInt32BE(pos);
    const type = buf.toString("ascii", pos + 4, pos + 8);
    const dataStart = pos + 8;
    const dataEnd = dataStart + len;
    if (dataEnd + 4 > buf.length) break;
    const data = buf.subarray(dataStart, dataEnd);
    if (type === "IHDR") {
      width = data.readUInt32BE(0);
      height = data.readUInt32BE(4);
      bitDepth = data[8];
      colorType = data[9];
      interlace = data[12];
    } else if (type === "PLTE") {
      plte = data;
    } else if (type === "tRNS") {
      trns = data;
    } else if (type === "IDAT") {
      idatParts.push(data);
    } else if (type === "IEND") {
      break;
    }
    pos = dataEnd + 4;
  }

  if (width <= 0 || height <= 0) {
    throw new Error("Invalid PNG dimensions in branding/orbit.png.");
  }
  if (bitDepth !== 8 && bitDepth !== 16) {
    throw new Error(`Unsupported PNG bit depth ${bitDepth}; expected 8 or 16.`);
  }
  const channelsByType = { 0: 1, 2: 3, 3: 1, 4: 2, 6: 4 };
  const channels = channelsByType[colorType];
  if (!channels) {
    throw new Error(`Unsupported PNG color type ${colorType}.`);
  }

  const raw = zlib.inflateSync(Buffer.concat(idatParts));
  const bytesPerSample = bitDepth === 16 ? 2 : 1;
  const bpp = channels * bytesPerSample;
  const rgba = Buffer.alloc(width * height * 4);

  const writePixel = (dstIdx, srcBuf, off) => {
    const sample = (ch) => (bitDepth === 16 ? srcBuf[off + ch * 2] : srcBuf[off + ch]);
    if (colorType === 6) {
      rgba[dstIdx] = sample(0);
      rgba[dstIdx + 1] = sample(1);
      rgba[dstIdx + 2] = sample(2);
      rgba[dstIdx + 3] = sample(3);
    } else if (colorType === 2) {
      rgba[dstIdx] = sample(0);
      rgba[dstIdx + 1] = sample(1);
      rgba[dstIdx + 2] = sample(2);
      rgba[dstIdx + 3] = 255;
    } else if (colorType === 4) {
      const g = sample(0);
      rgba[dstIdx] = g;
      rgba[dstIdx + 1] = g;
      rgba[dstIdx + 2] = g;
      rgba[dstIdx + 3] = sample(1);
    } else if (colorType === 0) {
      const g = sample(0);
      rgba[dstIdx] = g;
      rgba[dstIdx + 1] = g;
      rgba[dstIdx + 2] = g;
      rgba[dstIdx + 3] = 255;
    } else if (colorType === 3) {
      if (!plte) throw new Error("Indexed PNG missing PLTE chunk.");
      const idx = srcBuf[off];
      rgba[dstIdx] = plte[idx * 3] ?? 0;
      rgba[dstIdx + 1] = plte[idx * 3 + 1] ?? 0;
      rgba[dstIdx + 2] = plte[idx * 3 + 2] ?? 0;
      rgba[dstIdx + 3] = trns && idx < trns.length ? trns[idx] : 255;
    }
  };

  if (interlace === 0) {
    const stride = width * bpp;
    const { data } = unfilterScanlines(raw, width, height, bpp, stride);
    for (let y = 0; y < height; y += 1) {
      for (let x = 0; x < width; x += 1) {
        writePixel((y * width + x) * 4, data, y * stride + x * bpp);
      }
    }
  } else if (interlace === 1) {
    const passes = [
      [0, 0, 8, 8],
      [4, 0, 8, 8],
      [0, 4, 4, 8],
      [2, 0, 4, 4],
      [0, 2, 2, 4],
      [1, 0, 2, 2],
      [0, 1, 1, 2],
    ];
    let rawOff = 0;
    for (const [x0, y0, dx, dy] of passes) {
      const pw = Math.ceil(Math.max(0, width - x0) / dx);
      const ph = Math.ceil(Math.max(0, height - y0) / dy);
      if (pw === 0 || ph === 0) continue;
      const stride = pw * bpp;
      const { data, consumed } = unfilterScanlines(raw.subarray(rawOff), pw, ph, bpp, stride);
      rawOff += consumed;
      for (let py = 0; py < ph; py += 1) {
        const y = y0 + py * dy;
        for (let px = 0; px < pw; px += 1) {
          const x = x0 + px * dx;
          writePixel((y * width + x) * 4, data, py * stride + px * bpp);
        }
      }
    }
  } else {
    throw new Error(`Unsupported PNG interlace method ${interlace}.`);
  }

  return { width, height, rgba };
}

function resizeRgba(src, srcW, srcH, dstSize) {
  const dst = Buffer.alloc(dstSize * dstSize * 4);
  const scaleX = srcW / dstSize;
  const scaleY = srcH / dstSize;
  for (let dy = 0; dy < dstSize; dy += 1) {
    const sy0 = dy * scaleY;
    const sy1 = Math.min(srcH, (dy + 1) * scaleY);
    const iy0 = Math.floor(sy0);
    const iy1 = Math.min(srcH - 1, Math.floor(sy1 - 1e-6));
    for (let dx = 0; dx < dstSize; dx += 1) {
      const sx0 = dx * scaleX;
      const sx1 = Math.min(srcW, (dx + 1) * scaleX);
      const ix0 = Math.floor(sx0);
      const ix1 = Math.min(srcW - 1, Math.floor(sx1 - 1e-6));
      let r = 0;
      let g = 0;
      let b = 0;
      let a = 0;
      let weightSum = 0;
      for (let sy = iy0; sy <= iy1; sy += 1) {
        const wy = Math.min(sy1, sy + 1) - Math.max(sy0, sy);
        if (wy <= 0) continue;
        for (let sx = ix0; sx <= ix1; sx += 1) {
          const wx = Math.min(sx1, sx + 1) - Math.max(sx0, sx);
          if (wx <= 0) continue;
          const w = wx * wy;
          const idx = (sy * srcW + sx) * 4;
          const sa = src[idx + 3] / 255;
          r += src[idx] * sa * w;
          g += src[idx + 1] * sa * w;
          b += src[idx + 2] * sa * w;
          a += sa * w;
          weightSum += w;
        }
      }
      const outIdx = (dy * dstSize + dx) * 4;
      const outA = weightSum > 0 ? a / weightSum : 0;
      if (outA > 1e-5) {
        dst[outIdx] = Math.min(255, Math.round(r / a));
        dst[outIdx + 1] = Math.min(255, Math.round(g / a));
        dst[outIdx + 2] = Math.min(255, Math.round(b / a));
        dst[outIdx + 3] = Math.min(255, Math.round(outA * 255));
      }
    }
  }
  return dst;
}

function encodePng(width, height, rgba) {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;

  const stride = width * 4;
  const raw = Buffer.alloc(height * (1 + stride));
  for (let y = 0; y < height; y += 1) {
    const outRow = y * (1 + stride);
    raw[outRow] = 0;
    rgba.copy(raw, outRow + 1, y * stride, (y + 1) * stride);
  }
  const compressed = zlib.deflateSync(raw, { level: 9 });
  return Buffer.concat([
    PNG_SIG,
    makeChunk("IHDR", ihdr),
    makeChunk("IDAT", compressed),
    makeChunk("IEND", Buffer.alloc(0)),
  ]);
}

function writeTarget(relPath, buffer) {
  const dest = path.join(repoRoot, relPath);
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.writeFileSync(dest, buffer);
}

const sourcePngBuf = fs.readFileSync(pngSrc);
const decoded = decodePng(sourcePngBuf);
if (decoded.width !== decoded.height) {
  throw new Error(`Expected square branding/orbit.png, got ${decoded.width}x${decoded.height}.`);
}

const renderedPngs = new Map();
for (const size of [16, 32, 180, 192, 512]) {
  const resized = resizeRgba(decoded.rgba, decoded.width, decoded.height, size);
  renderedPngs.set(size, encodePng(size, size, resized));
}
renderedPngs.set(
  1024,
  decoded.width === 1024
    ? sourcePngBuf
    : encodePng(1024, 1024, resizeRgba(decoded.rgba, decoded.width, decoded.height, 1024)),
);

const svgBuf = fs.readFileSync(svgSrc);
const icoBuf = fs.readFileSync(icoSrc);

for (const target of [
  "assets/prod/logo.svg",
  "assets/prod/app-icon.icon/Assets/text.svg",
  "assets/nightly/app-icon.icon/Assets/text.svg",
  "assets/dev/app-icon.icon/Assets/text.svg",
]) {
  writeTarget(target, svgBuf);
}

for (const target of [
  "assets/prod/t3-black-windows.ico",
  "assets/prod/t3-black-web-favicon.ico",
  "assets/nightly/nightly-windows.ico",
  "assets/nightly/nightly-web-favicon.ico",
  "assets/dev/blueprint-windows.ico",
  "assets/dev/blueprint-web-favicon.ico",
  "apps/web/public/favicon.ico",
  "apps/desktop/resources/icon.ico",
]) {
  writeTarget(target, icoBuf);
}

const pngTargets = {
  1024: [
    "assets/prod/black-universal-1024.png",
    "assets/prod/black-macos-1024.png",
    "assets/prod/black-ios-1024.png",
    "assets/nightly/nightly-universal-1024.png",
    "assets/nightly/nightly-macos-1024.png",
    "assets/nightly/nightly-ios-1024.png",
    "assets/dev/blueprint-universal-1024.png",
    "assets/dev/blueprint-macos-1024.png",
    "assets/dev/blueprint-ios-1024.png",
  ],
  512: [
    "assets/prod/t3-black-web-icon-512x512.png",
    "assets/nightly/nightly-web-icon-512x512.png",
    "assets/dev/blueprint-web-icon-512x512.png",
    "apps/web/public/icon-512x512.png",
  ],
  192: [
    "assets/prod/t3-black-web-icon-192x192.png",
    "assets/nightly/nightly-web-icon-192x192.png",
    "assets/dev/blueprint-web-icon-192x192.png",
    "apps/web/public/icon-192x192.png",
  ],
  180: [
    "assets/prod/t3-black-web-apple-touch-180.png",
    "assets/nightly/nightly-web-apple-touch-180.png",
    "assets/dev/blueprint-web-apple-touch-180.png",
    "apps/web/public/apple-touch-icon.png",
  ],
  32: [
    "assets/prod/t3-black-web-favicon-32x32.png",
    "assets/nightly/nightly-web-favicon-32x32.png",
    "assets/dev/blueprint-web-favicon-32x32.png",
    "apps/web/public/favicon-32x32.png",
  ],
  16: [
    "assets/prod/t3-black-web-favicon-16x16.png",
    "assets/nightly/nightly-web-favicon-16x16.png",
    "assets/dev/blueprint-web-favicon-16x16.png",
    "apps/web/public/favicon-16x16.png",
  ],
};

for (const [sizeStr, targets] of Object.entries(pngTargets)) {
  const buf = renderedPngs.get(Number(sizeStr));
  for (const target of targets) {
    writeTarget(target, buf);
  }
}

// Build T3Wordmark.tsx from branding/orbit.svg while preserving the exported component symbol.
const rawSvg = svgBuf.toString("utf8");
const svgOpenMatch = rawSvg.match(/<svg\b([^>]*)>([\s\S]*)<\/svg>/i);
if (!svgOpenMatch) {
  throw new Error("branding/orbit.svg does not contain a root <svg>...</svg> element.");
}
const svgAttrs = svgOpenMatch[1];
const innerSvg = svgOpenMatch[2].replace(/<script\b[\s\S]*?<\/script>/gi, "").trim();
const viewBoxMatch = svgAttrs.match(/\bviewBox\s*=\s*["']([^"']+)["']/i);
let viewBox = viewBoxMatch?.[1]?.trim();
if (!viewBox) {
  const wMatch = svgAttrs.match(/\bwidth\s*=\s*["']([0-9.]+)(?:px)?["']/i);
  const hMatch = svgAttrs.match(/\bheight\s*=\s*["']([0-9.]+)(?:px)?["']/i);
  viewBox = wMatch && hMatch ? `0 0 ${wMatch[1]} ${hMatch[1]}` : "0 0 1024 1024";
}
const fillMatch = svgAttrs.match(/\bfill\s*=\s*["']([^"']+)["']/i);
const strokeMatch = svgAttrs.match(/\bstroke\s*=\s*["']([^"']+)["']/i);
const rootExtraAttrs = [
  fillMatch ? `fill=${JSON.stringify(fillMatch[1])}` : "",
  strokeMatch ? `stroke=${JSON.stringify(strokeMatch[1])}` : "",
]
  .filter(Boolean)
  .join(" ");

const wordmarkTsx = `import type { SVGProps } from "react";

const ORBIT_MARKUP = ${JSON.stringify(innerSvg)};

export function T3Wordmark(props: SVGProps<SVGSVGElement>) {
  return (
    <svg
      {...props}
      viewBox=${JSON.stringify(viewBox)}
      ${rootExtraAttrs}
      xmlns="http://www.w3.org/2000/svg"
      dangerouslySetInnerHTML={{ __html: ORBIT_MARKUP }}
    />
  );
}
`;
writeTarget("apps/web/src/components/T3Wordmark.tsx", Buffer.from(wordmarkTsx, "utf8"));
'@
  [IO.File]::WriteAllText($tempNodeScript, $nodeScript, $Utf8NoBom)
  & node $tempNodeScript $RepoRoot
  if ($LASTEXITCODE -ne 0) {
    throw "Asset generation script failed with exit code $LASTEXITCODE"
  }
} finally {
  Remove-Item -LiteralPath $tempNodeScript -Force -ErrorAction SilentlyContinue
}

# 3. Bulk non-test user-facing string sweep first (so factual attributions added below keep "T3 Code" intact)
$ExcludedRelativePaths = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
@(
  "apps/desktop/src/app/DesktopUserData.ts", # preserves Windows SafeStorage / Chromium legacy userData paths
  "packages/client-runtime/src/accessMatrix.ts" # preserves server-matched LINKED_MACHINE_PREFIX
) | ForEach-Object { [void]$ExcludedRelativePaths.Add($_) }

$SweepRoots = @("apps/desktop/src", "apps/web/src", "packages/client-runtime/src")
foreach ($rootRel in $SweepRoots) {
  $rootPath = Resolve-RepoPath $rootRel
  if (-not (Test-Path -LiteralPath $rootPath)) { continue }
  Get-ChildItem -LiteralPath $rootPath -Recurse -File -Include *.ts, *.tsx, *.json | ForEach-Object {
    $rel = [IO.Path]::GetRelativePath($RepoRoot, $_.FullName).Replace('\', '/')
    if ($ExcludedRelativePaths.Contains($rel)) { return }
    if ($rel -match '\.(?:test|browser\.test)\.[^.]+$') { return }
    $content = [IO.File]::ReadAllText($_.FullName, $Utf8NoBom)
    if ($content.Contains("T3 Code")) {
      $updated = $content.Replace("T3 Code", $ProductName)
      if ($updated -ne $content) {
        [IO.File]::WriteAllText($_.FullName, $updated, $Utf8NoBom)
      }
    }
  }
}

# 4. Desktop packaging, NSIS installer, identity, and disabling the official updater
Edit-RepoFile "apps/desktop/package.json" {
  param($text)
  Replace-Exact $text '"productName": "T3 Code (Beta)"' "`"productName`": `"$ProductName`"" "apps/desktop/package.json"
}

Edit-RepoFile "scripts/build-desktop-artifact.ts" {
  param($text)
  $t = $text
  $t = Replace-Exact $t 'const DESKTOP_APP_ID = "com.t3tools.t3code";' "const DESKTOP_APP_ID = `"$AppId`";" "scripts/build-desktop-artifact.ts (appId)"
  $t = Replace-Exact $t 'artifactName: "T3-Code-${version}-${arch}.${ext}",' 'artifactName: "OrbitDesk-Pool-${version}-${arch}.${ext}",' "scripts/build-desktop-artifact.ts (artifactName)"
  $t = Replace-Exact $t '? "T3 Code (Nightly)"' "? `"$ProductName (Nightly)`"" "scripts/build-desktop-artifact.ts (nightly productName)"
  $t = Replace-Exact $t ': (desktopPackageJson.productName ?? "T3 Code");' ": (desktopPackageJson.productName ?? `"$ProductName`");" "scripts/build-desktop-artifact.ts (default productName)"
  $oldPublishBlock = @'
  if (!isDesktopPreviewVersion(version)) {
    const publishConfig = yield* resolveGitHubPublishConfig(updateChannel);
    if (publishConfig) {
      buildConfig.publish = [publishConfig];
    } else if (mockUpdates) {
      buildConfig.publish = [
        {
          provider: "generic",
          url: resolveMockUpdateServerUrl(mockUpdateServerPort),
        },
      ];
    }
  }
'@
  $newPublishBlock = @'
  if (!isDesktopPreviewVersion(version) && mockUpdates) {
    buildConfig.publish = [
      {
        provider: "generic",
        url: resolveMockUpdateServerUrl(mockUpdateServerPort),
      },
    ];
  }
'@
  $t = Replace-Exact $t $oldPublishBlock $newPublishBlock "scripts/build-desktop-artifact.ts (publish)"
  $t = Replace-Exact $t 'name: "T3 Code",
          schemes: ["t3code", "t3code-dev"],' "name: `"$ProductName`",
          schemes: [`"t3code`", `"t3code-dev`"]," "scripts/build-desktop-artifact.ts (protocols)"
  $t = Replace-Exact $t '"T3 Code is an open-source desktop app for coding agents. Work with your existing agent subscriptions, review code changes, and run commands in your projects. Connect from desktop, web, or mobile to continue working remotely.",' "`"$ProductName is an unofficial desktop app for coding agents based on the T3 Code source code, maintained by $OrgName and not affiliated with T3 Tools, Inc.`"," "scripts/build-desktop-artifact.ts (description)"
  $t = Replace-Exact $t 'homepage: "https://t3.codes",' "homepage: `"$ForkRepoUrl`"," "scripts/build-desktop-artifact.ts (homepage)"
  $t = Replace-Exact $t 'author: "T3 Tools",' "author: `"$OrgName`"," "scripts/build-desktop-artifact.ts (author)"
  $t = Replace-Exact $t 'Command.withDescription("Build a desktop artifact for T3 Code.")' "Command.withDescription(`"Build a desktop artifact for $ProductName.`")" "scripts/build-desktop-artifact.ts (command description)"
  return $t
}

Edit-RepoFile "apps/desktop/resources/installer.nsh" {
  param($text)
  $t = $text
  $t = Replace-Exact $t "'T3 Code (Alpha)', 'T3 Code (Beta)', 'T3 Code (Nightly)'" "'$ProductName', '$ProductName (Nightly)', 'T3 Code (Alpha)', 'T3 Code (Beta)', 'T3 Code (Nightly)'" "installer.nsh (running check)"
  $t = Replace-Exact $t '${If} $1 == "T3 Code (Alpha)"' "`${If} `$1 == `"$ProductName`"`n      `${OrIf} `$1 == `"$ProductName (Nightly)`"`n      `${OrIf} `$1 == `"T3 Code (Alpha)`"" "installer.nsh (If branch)"
  return $t
}

Edit-RepoFile "apps/desktop/src/app/DesktopEnvironment.ts" {
  param($text)
  $t = $text
  $t = Replace-Exact $t "const APP_BASE_NAME = `"$ProductName`";" "const APP_BASE_NAME = `"$ProductName`";" "DesktopEnvironment.ts (APP_BASE_NAME)"
  $t = Replace-Exact $t 'displayName: `${APP_BASE_NAME} (${stageLabel})`,' 'displayName: `${APP_BASE_NAME} (${stageLabel}, Unofficial)`,' "DesktopEnvironment.ts (displayName)"
  $t = Replace-Exact $t 'isDevelopment ? "com.t3tools.t3code.dev" : "com.t3tools.t3code",' "isDevelopment ? `"$AppId.dev`" : `"$AppId`"," "DesktopEnvironment.ts (appUserModelId)"
  return $t
}

Edit-RepoFile "apps/desktop/src/app/DesktopAppIdentity.ts" {
  param($text)
  $oldAbout = @'
    yield* electronApp.setAboutPanelOptions({
      applicationName: environment.displayName,
      applicationVersion: environment.appVersion,
      version: Option.getOrElse(commitHash, () => "unknown"),
    });
'@
  $newAbout = @"
    yield* electronApp.setAboutPanelOptions({
      applicationName: environment.displayName,
      applicationVersion: environment.appVersion,
      version: Option.getOrElse(commitHash, () => "unknown"),
      copyright: "$UnofficialAttribution",
    });
"@
  Replace-Exact $text $oldAbout $newAbout "DesktopAppIdentity.ts (about panel)"
}

Edit-RepoFile "apps/desktop/src/app/DesktopEarlyElectronStartup.ts" {
  param($text)
  Replace-Exact $text 'isDevelopment ? "com.t3tools.T3Code.Development.desktop" : "com.t3tools.T3Code.desktop";' "isDevelopment ? `"$AppId.Development.desktop`" : `"$AppId.desktop`";" "DesktopEarlyElectronStartup.ts"
}

Edit-RepoFile "apps/desktop/src/updates/DesktopUpdates.ts" {
  param($text)
  $oldFn = @'
function getAutoUpdateDisabledReason(args: {
  policy: DesktopUpdatePolicy.UpdatePolicy;
  isDevelopment: boolean;
  isPackaged: boolean;
  platform: NodeJS.Platform;
  appImage?: string | undefined;
  isDebPackage: boolean;
  manualInstall: boolean;
  disabledByEnv: boolean;
  hasUpdateFeedConfig: boolean;
}): string | null {
  if (args.policy.mode === "off") {
    return args.policy.message ?? "Updates are turned off on this machine.";
  }
  if (!args.hasUpdateFeedConfig) {
    return "Automatic updates are not available because no update feed is configured.";
  }
  if (args.isDevelopment || !args.isPackaged) {
    return "Automatic updates are only available in packaged production builds.";
  }
  if (args.disabledByEnv) {
    return "Automatic updates are disabled by the T3CODE_DISABLE_AUTO_UPDATE setting.";
  }
  if (args.manualInstall) return null;
  if (args.platform === "linux" && !args.appImage && !args.isDebPackage) {
    return m(
      msg(
        "If you extracted an AppImage, point your shortcut to the original AppImage or install the .deb on Ubuntu or Debian. If you used a package manager, update through it.",
      ),
    );
  }
  return null;
}
'@
  $newFn = @'
function getAutoUpdateDisabledReason(args: {
  policy: DesktopUpdatePolicy.UpdatePolicy;
  isDevelopment: boolean;
  isPackaged: boolean;
  platform: NodeJS.Platform;
  appImage?: string | undefined;
  isDebPackage: boolean;
  manualInstall: boolean;
  disabledByEnv: boolean;
  hasUpdateFeedConfig: boolean;
}): string | null {
  void args;
  return m(
    msg(
      "Automatic updates are disabled in this unofficial OrbitDesk Pool build by Axiom3D-YT.",
    ),
  );
}
'@
  Replace-Exact $text $oldFn $newFn "DesktopUpdates.ts (getAutoUpdateDisabledReason)"
}

Edit-RepoFile "apps/desktop/src/app/DesktopStartupRecovery.ts" {
  param($text)
  $t = $text
  $t = Replace-Exact $t 'import { CLI_RELEASES_PAGE_URL } from "@t3tools/shared/cliRelease";' "const ORBITDESK_RELEASES_PAGE_URL = `"$ForkReleasesUrl`";" "DesktopStartupRecovery.ts (releases url)"
  $t = Replace-Exact $t 'yield* electronShell.openExternal(CLI_RELEASES_PAGE_URL);' 'yield* electronShell.openExternal(ORBITDESK_RELEASES_PAGE_URL);' "DesktopStartupRecovery.ts (openExternal)"
  return $t
}

Edit-RepoFile "apps/desktop/src/window/DesktopFrontendPages.ts" {
  param($text)
  $text.Replace("T3 Tools’", "$OrgName’s")
}

# 5. Bundled Web UI: Splash screen, title, manifest, wordmark, sidebar badge, about, onboarding, star prompt
Edit-RepoFile "apps/web/index.html" {
  param($text)
  $t = $text
  $oldCardCss = @'
      #boot-shell-card {
        position: relative;
        z-index: 1;
        display: flex;
        align-items: center;
        justify-content: center;
        width: 96px;
        height: 96px;
      }
'@
  $newCardCss = @'
      #boot-shell-card {
        position: relative;
        z-index: 1;
        display: flex;
        flex-direction: column;
        align-items: center;
        justify-content: center;
        gap: 10px;
        min-width: 240px;
        padding: 12px 16px;
      }

      #boot-shell-brand {
        display: flex;
        flex-direction: column;
        align-items: center;
        gap: 4px;
        text-align: center;
      }

      #boot-shell-name {
        margin: 0;
        font-size: 15px;
        font-weight: 600;
        letter-spacing: -0.01em;
      }

      #boot-shell-unofficial {
        margin: 0;
        padding: 2px 8px;
        border-radius: 999px;
        background: color-mix(in srgb, #f59e0b 18%, transparent);
        color: #d97706;
        font-size: 11px;
        font-weight: 600;
        letter-spacing: 0.02em;
      }

      html.dark #boot-shell-unofficial {
        color: #fbbf24;
      }
'@
  $t = Replace-Exact $t $oldCardCss $newCardCss "apps/web/index.html (boot shell css)"
  $t = Replace-Exact $t '<title>T3 Code</title>' "<title>$ProductName (Unofficial)</title>" "apps/web/index.html (title)"
  $oldCardHtml = @'
        <div id="boot-shell-card" aria-label="T3 Code splash screen">
          <img id="boot-shell-logo" src="/apple-touch-icon.png" alt="T3 Code" />
'@
  $newCardHtml = @"
        <div id="boot-shell-card" aria-label="$ProductName splash screen">
          <img id="boot-shell-logo" src="/apple-touch-icon.png" alt="$ProductName" />
          <div id="boot-shell-brand">
            <p id="boot-shell-name">$ProductName</p>
            <p id="boot-shell-unofficial">Unofficial Fork · $OrgName</p>
          </div>
"@
  $t = Replace-Exact $t $oldCardHtml $newCardHtml "apps/web/index.html (boot shell html)"
  $t = $t.Replace("T3 Code opens when it's done.", "$ProductName opens when it's done.")
  return $t
}

Edit-RepoFile "apps/web/public/manifest.webmanifest" {
  param($text)
  $t = $text
  $t = Replace-Exact $t '"name": "T3 Code",' "`"name`": `"$ProductName (Unofficial)`"," "manifest.webmanifest (name)"
  $t = Replace-Exact $t '"short_name": "T3 Code",' "`"short_name`": `"$ProductName`"," "manifest.webmanifest (short_name)"
  return $t
}

Edit-RepoFile "apps/web/vite.config.ts" {
  param($text)
  Replace-Exact $text 'formatAppDisplayName({ baseName: "T3 Code", stageLabel })' "formatAppDisplayName({ baseName: `"$ProductName`", stageLabel })" "apps/web/vite.config.ts"
}

Edit-RepoFile "apps/web/src/branding.ts" {
  param($text)
  $t = $text
  $t = Replace-Exact $t 'export const DESKTOP_DOWNLOAD_URL = "https://t3.codes/download";' "export const DESKTOP_DOWNLOAD_URL = `"$ForkReleasesUrl`";" "apps/web/src/branding.ts (download url)"
  $t = Replace-Exact $t 'export const MOBILE_APP_URL = "https://t3.codes/mobile";' "export const MOBILE_APP_URL = `"$ForkRepoUrl`";" "apps/web/src/branding.ts (mobile url)"
  return $t
}

Edit-RepoFile "apps/web/src/branding.logic.ts" {
  param($text)
  $oldFormat = @'
export function formatAppDisplayName(input: {
  readonly baseName: string;
  readonly stageLabel: string;
}): string {
  if (input.stageLabel.trim().toLowerCase() === "latest") {
    return input.baseName;
  }

  return `${input.baseName} (${input.stageLabel})`;
}
'@
  $newFormat = @'
export function formatAppDisplayName(input: {
  readonly baseName: string;
  readonly stageLabel: string;
}): string {
  if (input.stageLabel.trim().toLowerCase() === "latest") {
    return `${input.baseName} (Unofficial)`;
  }

  return `${input.baseName} (${input.stageLabel}, Unofficial)`;
}
'@
  Replace-Exact $text $oldFormat $newFormat "apps/web/src/branding.logic.ts"
}

Edit-RepoFile "apps/web/src/components/sidebar/SidebarChrome.tsx" {
  param($text)
  $t = $text
  $t = Replace-Exact $t "aria-label={gt``$ProductName home``}" "aria-label={gt``$ProductName home``}" "SidebarChrome.tsx (aria-label)"
  $oldMark = @'
function SidebarBrandMark({ onBackdrop }: { onBackdrop: boolean }) {
  return (
    <span className="inline-flex min-w-0 items-baseline gap-1 text-sm font-medium tracking-tight">
      <T3Wordmark aria-label="T3" className="h-[1cap] w-auto shrink-0" />
      <span
        className={cn(
          "truncate [text-box:trim-both_cap_alphabetic] supports-[text-box:trim-both_cap_alphabetic]:py-1",
          onBackdrop ? "text-white/70" : "text-muted-foreground",
        )}
      >
        {/* oxlint-disable-next-line t3code/no-untranslated-copy -- product wordmark */}
        {"Code"}
      </span>
    </span>
  );
}
'@
  $newMark = @"
function SidebarBrandMark({ onBackdrop }: { onBackdrop: boolean }) {
  return (
    <span className="inline-flex min-w-0 items-center gap-1.5 text-sm font-medium tracking-tight">
      <T3Wordmark aria-hidden className="size-4 shrink-0" />
      <span
        className={cn(
          "truncate [text-box:trim-both_cap_alphabetic] supports-[text-box:trim-both_cap_alphabetic]:py-1",
          onBackdrop ? "text-white" : "text-foreground",
        )}
      >
        {/* oxlint-disable-next-line t3code/no-untranslated-copy -- product wordmark */}
        {"$ProductName"}
      </span>
      <span
        className={cn(
          "shrink-0 rounded px-1 py-0.5 text-[10px] leading-none font-semibold uppercase tracking-wide",
          onBackdrop
            ? "bg-white/20 text-white"
            : "bg-amber-500/15 text-amber-600 dark:text-amber-400",
        )}
      >
        {/* oxlint-disable-next-line t3code/no-untranslated-copy -- unofficial fork indicator */}
        {"Unofficial"}
      </span>
    </span>
  );
}
"@
  Replace-Exact $t $oldMark $newMark "SidebarChrome.tsx (SidebarBrandMark)"
}

Edit-RepoFile "apps/web/src/components/ui/standalone-page.tsx" {
  param($text)
  $oldHeader = @"
        <span className="flex items-baseline gap-1.5" role="img" aria-label="$ProductName">
          <T3Wordmark className="h-3 w-auto shrink-0 text-foreground" aria-hidden />
          {/* oxlint-disable-next-line t3code/no-untranslated-copy -- product wordmark */}
          <span className="text-lg font-medium tracking-tight">Code</span>
        </span>
"@
  $newHeader = @"
        <span className="flex items-center gap-2" role="img" aria-label="$ProductName (Unofficial)">
          <T3Wordmark className="size-4 shrink-0 text-foreground" aria-hidden />
          {/* oxlint-disable-next-line t3code/no-untranslated-copy -- product wordmark */}
          <span className="text-lg font-medium tracking-tight">$ProductName</span>
          <span className="rounded bg-amber-500/15 px-1.5 py-0.5 text-[10px] font-semibold uppercase tracking-wide text-amber-600 dark:text-amber-400">
            Unofficial
          </span>
        </span>
"@
  Replace-Exact $text $oldHeader $newHeader "standalone-page.tsx"
}

Edit-RepoFile "apps/web/src/components/settings/AboutVersionTitle.tsx" {
  param($text)
  $oldEnd = @'
        />
      </code>
    </span>
  );
}
'@
  $newEnd = @'
        />
      </code>
      <span className="rounded bg-amber-500/15 px-1.5 py-0.5 text-[10px] font-semibold uppercase tracking-wide text-amber-600 dark:text-amber-400">
        <T>Unofficial</T>
      </span>
    </span>
  );
}
'@
  Replace-Exact $text $oldEnd $newEnd "AboutVersionTitle.tsx"
}

Edit-RepoFile "apps/web/src/components/settings/SettingsPanels.tsx" {
  param($text)
  $t = $text
  $oldAboutSection = '      <SettingsSection id="about" title={gt`App`}>'
  $newAboutSection = @"
      <SettingsSection id="about" title={gt``App``}>
        <SettingsRow
          title={gt``$ProductName (Unofficial)``}
          description={gt``Maintained by $OrgName ($AppId). An unofficial fork based on the T3 Code source code; not affiliated with, endorsed by, or maintained by T3 Tools, Inc.``}
        />
"@
  $t = Replace-Exact $t $oldAboutSection $newAboutSection "SettingsPanels.tsx (AboutSettingsPanel)"
  return $t.Replace("send it to the T3 team if you approve.", "send it to the maintainer if you approve.")
}

Edit-RepoFile "apps/web/src/components/onboarding/DesktopSignInStep.tsx" {
  param($text)
  $oldWelcome = @"
            <h1 className="text-3xl font-semibold tracking-tight text-foreground">
              <T>Welcome to $ProductName</T>
            </h1>
"@
  $newWelcome = @"
            <h1 className="text-3xl font-semibold tracking-tight text-foreground">
              <T>Welcome to $ProductName</T>
            </h1>
            <p className="mt-1.5 text-xs font-medium text-amber-600 dark:text-amber-400">
              <T>$UnofficialAttribution</T>
            </p>
"@
  Replace-Exact $text $oldWelcome $newWelcome "DesktopSignInStep.tsx"
}

Edit-RepoFile "apps/web/src/components/NoProjectsHero.tsx" {
  param($text)
  $oldClosing = @'
              </div>
            </EmptyHeader>
          </div>
        </Empty>
'@
  $newClosing = @"
              </div>
              <p className="mt-6 text-xs text-muted-foreground">
                <T>$ProductName · Unofficial fork by $OrgName (not affiliated with T3 Tools, Inc.)</T>
              </p>
            </EmptyHeader>
          </div>
        </Empty>
"@
  Replace-Exact $text $oldClosing $newClosing "NoProjectsHero.tsx"
}

Edit-RepoFile "apps/web/src/components/GitHubStarPrompt.tsx" {
  param($text)
  Replace-Exact $text 'export async function recordPromptSent(environmentId: EnvironmentId): Promise<void> {' "export async function recordPromptSent(environmentId: EnvironmentId): Promise<void> {`n  void environmentId;`n  return;" "GitHubStarPrompt.tsx (disable prompt)"
}

Edit-RepoFile "apps/web/src/lib/bootError.ts" {
  param($text)
  $t = $text
  $t = Replace-Exact $t 'const DOWNLOAD_URL = "https://t3.codes/download";' "const DOWNLOAD_URL = `"$ForkReleasesUrl`";" "bootError.ts (DOWNLOAD_URL)"
  $t = Replace-Exact $t 'const ISSUE_URL = "https://github.com/pingdotgg/t3code/issues/new";' "const ISSUE_URL = `"$ForkIssuesUrl`";" "bootError.ts (ISSUE_URL)"
  return $t
}

Edit-RepoFile "apps/web/src/legalLinks.ts" {
  param($text)
  Replace-Exact $text 'export const PRIVACY_POLICY_URL = "https://t3.codes/privacy-policy";' "export const PRIVACY_POLICY_URL = `"$ForkRepoUrl`";" "legalLinks.ts"
}

Edit-RepoFile "apps/web/src/components/desktopUpdate.logic.ts" {
  param($text)
  Replace-Exact $text 'const DEFAULT_DESKTOP_RELEASE_REPOSITORY = "pingdotgg/t3code";' 'const DEFAULT_DESKTOP_RELEASE_REPOSITORY = "Axiom3D-YT/orbitdesk-pool";' "desktopUpdate.logic.ts"
}

Write-Host "[brand-pool] Completed rebranding for $ProductName ($OrgName / $AppId)."
