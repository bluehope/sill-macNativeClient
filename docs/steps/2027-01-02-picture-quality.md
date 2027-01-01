# Measure errors on two registered SDR crops

Build from the root with `swiftc -O Scripts/picture-quality/{score,main}.swift -o /tmp/picture-quality`.
Run `/tmp/picture-quality WIDTH HEIGHT ref.bgra decoded.bgra`. Supply two
distinct files, at least 10×10, in matching row order. Use tightly packed
opaque BGRA8, sRGB, without row padding. Alpha is ignored. Use synthetic
crops with known text, the same content marker, scale, pixel rectangle,
transfer function and frame. Record where the decoded pixels came from.
No capture or alignment correction takes place. Keep raw frames private.

The JSON object describes the interior, dropping a one-pixel rim for
neighbour samples. Compare only center matches from independently verified
pairs. A better luma match at any of the eight neighbouring offsets marks
the pair shifted. A tie marks it ambiguous. These scores remain diagnostic.
The local search cannot rule out a wrong frame or a larger shift.

- luma_mae and rgb_mae are mean absolute errors in 8-bit levels. Luma uses
  (54R + 183G + 19B)/256. RGB averages the three channel errors.
- psnr_db is 10 log10(255² / luma MSE). For exact luma the key is omitted
  and exact_luma is true. Do not substitute a finite maximum.
- edge_error_pct sums absolute signed gradient differences right and down
  where the reference luma gradient magnitude is at least 35. Divide by
  the sum of those magnitudes and multiply by 100. No edges omits the key.
- block_ssim uses non-overlapping 8×8 luma windows, population moments,
  K1=0.01 and K2=0.03. Weight by pixel count including partial blocks.
  Keep this variant separate from Gaussian-window SSIM.

These are pixel errors. They cannot identify text or measure readability.
Run Tests/checks/picture-quality/run.sh for known answers.
