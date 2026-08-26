# Bitmap text + markers for overlaying temperature annotations on RGB images.
# Uses an embedded 8x8 public-domain font (only the glyphs needed for labels).

# ──────────────────────────── Bitmap font (8x8) ─────────────────────────────
# Each glyph = 8 bytes (rows), bit 7 = leftmost pixel.
const FONT8X8 = Dict{Char,Vector{UInt8}}(
    ' ' => [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    '0' => [0x3C, 0x66, 0x6E, 0x76, 0x66, 0x66, 0x3C, 0x00],
    '1' => [0x18, 0x1C, 0x18, 0x18, 0x18, 0x18, 0x7E, 0x00],
    '2' => [0x3C, 0x66, 0x06, 0x0C, 0x18, 0x30, 0x7E, 0x00],
    '3' => [0x3C, 0x66, 0x06, 0x1C, 0x06, 0x66, 0x3C, 0x00],
    '4' => [0x06, 0x0E, 0x1E, 0x66, 0x7F, 0x06, 0x06, 0x00],
    '5' => [0x7E, 0x60, 0x7C, 0x06, 0x06, 0x66, 0x3C, 0x00],
    '6' => [0x3C, 0x66, 0x60, 0x7C, 0x66, 0x66, 0x3C, 0x00],
    '7' => [0x7E, 0x06, 0x0C, 0x18, 0x18, 0x18, 0x18, 0x00],
    '8' => [0x3C, 0x66, 0x66, 0x3C, 0x66, 0x66, 0x3C, 0x00],
    '9' => [0x3C, 0x66, 0x66, 0x3E, 0x06, 0x66, 0x3C, 0x00],
    '.' => [0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C, 0x00],
    '-' => [0x00, 0x00, 0x00, 0x3C, 0x00, 0x00, 0x00, 0x00],
    'C' => [0x3C, 0x66, 0x60, 0x60, 0x60, 0x66, 0x3C, 0x00],
    'F' => [0x7E, 0x60, 0x60, 0x78, 0x60, 0x60, 0x60, 0x00],
    'm' => [0x00, 0x00, 0x76, 0x7F, 0x6B, 0x63, 0x63, 0x00],
    'i' => [0x18, 0x00, 0x38, 0x18, 0x18, 0x18, 0x3C, 0x00],
    'n' => [0x00, 0x00, 0x7C, 0x66, 0x66, 0x66, 0x66, 0x00],
    'a' => [0x00, 0x00, 0x3C, 0x06, 0x3E, 0x66, 0x3E, 0x00],
    'x' => [0x00, 0x00, 0x66, 0x3C, 0x18, 0x3C, 0x66, 0x00],
    # Degree sign: small circle at the top of the cell.
    '°' => [0x18, 0x24, 0x18, 0x00, 0x00, 0x00, 0x00, 0x00],
)

# Draw one 8x8 glyph at pixel (x, y) in the given color (r,g,b).
function draw_glyph!(rgb::Array{UInt8,3}, x::Int, y::Int, glyph::Vector{UInt8},
                     color::NTuple{3,UInt8})
    h, w = size(rgb, 1), size(rgb, 2)
    for row in 1:8
        py = y + row - 1
        (py < 1 || py > h) && continue
        bits = glyph[row]
        for col in 1:8
            px = x + col - 1
            (px < 1 || px > w) && continue
            if bits & (0x80 >> (col - 1)) != 0
                rgb[py, px, 1], rgb[py, px, 2], rgb[py, px, 3] = color
            end
        end
    end
end

# Draw a string at (x, y). Returns the width in pixels.
function draw_text!(rgb::Array{UInt8,3}, x::Int, y::Int, text::AbstractString,
                    color::NTuple{3,UInt8})
    for (i, ch) in enumerate(text)
        glyph = get(FONT8X8, ch, FONT8X8[' '])
        draw_glyph!(rgb, x + (i - 1) * 8, y, glyph, color)
    end
    return length(text) * 8
end

"""
    draw_text_outline!(rgb, x, y, text)

Draw `text` in white with a 1px black outline for readability on any
background.
"""
function draw_text_outline!(rgb::Array{UInt8,3}, x::Int, y::Int, text::AbstractString)
    white = (UInt8(255), UInt8(255), UInt8(255))
    black = (UInt8(0), UInt8(0), UInt8(0))
    for dy in -1:1, dx in -1:1
        (dx == 0 && dy == 0) && continue
        draw_text!(rgb, x + dx, y + dy, text, black)
    end
    draw_text!(rgb, x, y, text, white)
end

"""
    draw_crosshair!(rgb, cx, cy, color, radius=8)

Draw a crosshair marker centered at pixel `(cx, cy)`.
"""
function draw_crosshair!(rgb::Array{UInt8,3}, cx::Int, cy::Int,
                         color::NTuple{3,UInt8}, radius::Int=8)
    h, w = size(rgb, 1), size(rgb, 2)
    for d in -radius:radius
        for (px, py) in [(cx + d, cy), (cx, cy + d)]
            (1 ≤ px ≤ w && 1 ≤ py ≤ h) || continue
            rgb[py, px, 1], rgb[py, px, 2], rgb[py, px, 3] = color
        end
    end
    # Center dot
    if 1 ≤ cx ≤ w && 1 ≤ cy ≤ h
        rgb[cy, cx, 1], rgb[cy, cx, 2], rgb[cy, cx, 3] = color
    end
end

"""
    upscale_nn(rgb, factor) -> Array{UInt8,3}

Nearest-neighbor upscale of an `h×w×3` RGB array by an integer `factor`.
"""
function upscale_nn(rgb::Array{UInt8,3}, factor::Int)
    h, w, _ = size(rgb)
    out = Array{UInt8}(undef, h * factor, w * factor, 3)
    for r in 1:h*factor, c in 1:w*factor
        sr, sc = cld(r, factor), cld(c, factor)
        out[r, c, 1] = rgb[sr, sc, 1]
        out[r, c, 2] = rgb[sr, sc, 2]
        out[r, c, 3] = rgb[sr, sc, 3]
    end
    return out
end

"""
    draw_scale!(rgb, tmin, tmax; bar_width=16)

Draw a vertical temperature scale bar on the right edge of `rgb`. The bar is
filled with the inferno colormap from `tmax` (top) to `tmin` (bottom), with
labels for min, max, and midpoint temperatures.
"""
function draw_scale!(rgb::Array{UInt8,3}, tmin::Real, tmax::Real;
                     bar_width::Int=16)
    h, w, _ = size(rgb)
    bar_left = max(1, w - bar_width + 1)
    t_range = tmax - tmin
    lut = inferno_lut()
    for y in 1:h
        frac = t_range <= 0 ? 0.5 : (h - y) / (h - 1)
        idx = clamp(round(Int, frac * 255), 0, 255) + 1
        r, g, b = lut[idx]
        for x in bar_left:w
            rgb[y, x, 1] = r
            rgb[y, x, 2] = g
            rgb[y, x, 3] = b
        end
    end
    # Labels: max at top, min at bottom, midpoint in middle.
    labels = [
        (@sprintf("%.1f", tmax), 2),
        (@sprintf("%.1f", (tmax + tmin) / 2), (h - 8) ÷ 2),
        (@sprintf("%.1f", tmin), h - 9),
    ]
    label_x = max(1, bar_left - 8 * 6 - 2)  # 6 chars ≈ 48px, keep inside left of bar
    for (text, ly) in labels
        # Right-align numeric labels next to the bar.
        tw = length(text) * 8
        lx = max(1, bar_left - tw - 2)
        draw_text_outline!(rgb, lx, ly, text)
    end
    return rgb
end

"""
    annotate_temperatures(rgb, temp_c; scale=8, radius=10,
                          show_center=true, show_scale=true) -> Array{UInt8,3}

Upscale `rgb` by `scale` (so 8px bitmap labels are legible), then draw:
- red/blue crosshairs and labels at the hottest/coldest pixels
- a green crosshair and label at the center of the frame
- a vertical temperature scale bar on the right edge

`rgb` is an `h×w×3` `UInt8` array (e.g. from [`colorize`](@ref)) and `temp_c`
is the matching `h×w` matrix of pixel temperatures in °C.
"""
function annotate_temperatures(rgb::Array{UInt8,3}, temp_c::AbstractMatrix;
                               scale::Int=8, radius::Int=10,
                               show_center::Bool=true,
                               show_scale::Bool=true)
    big = upscale_nn(rgb, scale)
    bh, bw, _ = size(big)
    # Reserve space on the right for the scale bar.
    effective_bw = show_scale ? max(1, bw - 24) : bw

    # Find min/max pixel locations in the original image.
    max_val, max_lin = findmax(temp_c)
    min_val, min_lin = findmin(temp_c)
    max_idx = CartesianIndices(temp_c)[max_lin]
    min_idx = CartesianIndices(temp_c)[min_lin]
    # Convert to upscaled pixel coords (center of the source pixel).
    max_cx = (max_idx[2] - 1) * scale + scale ÷ 2
    max_cy = (max_idx[1] - 1) * scale + scale ÷ 2
    min_cx = (min_idx[2] - 1) * scale + scale ÷ 2
    min_cy = (min_idx[1] - 1) * scale + scale ÷ 2

    # Markers: red for max, blue for min.
    red  = (UInt8(220), UInt8(40), UInt8(40))
    blue = (UInt8(40), UInt8(120), UInt8(220))
    green = (UInt8(40), UInt8(220), UInt8(40))
    draw_crosshair!(big, max_cx, max_cy, red, radius)
    draw_crosshair!(big, min_cx, min_cy, blue, radius)

    # Labels with outlined text for readability.
    max_label = @sprintf("max %.2f°C", max_val)
    min_label = @sprintf("min %.2f°C", min_val)
    label_w = length(max_label) * 8

    # Place labels: to the right of marker if room, else to the left.
    max_lx = max_cx + 14 + label_w ≤ effective_bw ? max_cx + 14 : max_cx - 14 - label_w
    min_lx = min_cx + 14 + label_w ≤ effective_bw ? min_cx + 14 : min_cx - 14 - label_w
    # Clamp vertically so label (8px tall) stays in frame.
    max_ly = clamp(max_cy - 4, 1, bh - 8)
    min_ly = clamp(min_cy - 4, 1, bh - 8)

    draw_text_outline!(big, max_lx, max_ly, max_label)
    draw_text_outline!(big, min_lx, min_ly, min_label)

    if show_center
        # Center crosshair and temperature.
        ch, cw = size(temp_c)
        center_row = (ch + 1) ÷ 2
        center_col = (cw + 1) ÷ 2
        center_cx = (center_col - 1) * scale + scale ÷ 2
        center_cy = (center_row - 1) * scale + scale ÷ 2
        center_temp = temp_c[center_row, center_col]
        draw_crosshair!(big, center_cx, center_cy, green, radius)
        center_label = @sprintf("center %.2f°C", center_temp)
        # Place label above the crosshair if room, else below.
        clx = clamp(center_cx - (length(center_label) * 8) ÷ 2, 1, bw - length(center_label) * 8)
        cly = center_cy - radius - 12 ≥ 1 ? center_cy - radius - 12 : center_cy + radius + 4
        draw_text_outline!(big, clx, cly, center_label)
    end

    if show_scale
        draw_scale!(big, min_val, max_val; bar_width=24)
    end

    return big
end
