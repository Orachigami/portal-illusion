# Image task: before.png -> after.png

## Answer (settings to turn before.png into after.png)

Only **Color Grading** needs to change. Everything else stays at the values in params.png.

| Group | Parameter | Value in params.png | Set to |
|---|---|---|---|
| Color Grading | Saturation | 1.0 | **1.1** (1.1–1.25; the sky alone fits best at about 1.25) |
| Color Grading | Gamma | 1.0 | **0.93** (0.89–0.93) |
| Color Grading | Contrast | 1.0 | **1.05** (1.0–1.05; small effect) |
| Color Grading | Gain | 1.0 | **0.94** |
| Color Grading | Temperature / Tint | 6500 / 0 | unchanged (the fitted shift is about 0) |
| Image Effects | Sharpness | 0.0 | unchanged, or lower if the "before" shot had sharpening on (see below) |
| Bloom, Exposure, Vignette, Chromatic Aberration, Filter, Motion Blur, Ambient Occlusion | — | as shown | unchanged |

## How the values were found

I compared the two 1920x1080 screenshots pixel by pixel.

- **Alignment.** I cross-correlated the castle, character and grass regions over shifts of ±6 px. The best shift was (0, 0) every time, so the camera did not move.
- **Global colour fit.** I fitted an Unreal-style grading model (saturation → contrast around 0.18 → gamma → gain, in linear space) by least squares over 39k pixels.
  - Result: Saturation 1.09, Contrast 1.05, Gamma 0.93, Gain 0.94, temperature shift about 0.
  - Error (RMSE, 0–255 scale) drops from 18.1 with no change to 13.7.
- **Saturation is the main change.** Average chroma rises from 84 to 95. The sky's red channel drops from 52 to 23, and the blue channel of the grass drops from 19 to about 1.
- **Gamma below 1 is the second change.** It darkens mid and dark tones while bright tones barely move:
  - Brightness 64–79 falls to about 57.
  - Brightness 160–175 changes only to about 164.
  - The character's dark areas become crushed: the 25th percentile of the face goes from 17 to 1.
- **Not a vignette.** Corners change by the same ratio as the centre.

## Why distant objects look different

The distant castle seems almost untouched (its median goes from 145 to 143). This is not a distance-based effect:

- The castle is bright and nearly grey, and saturation and gamma hardly change bright grey pixels.
- The sky is the farthest thing in the scene, yet it changes as much as the nearby grass.
- No depth-dependent parameter (fog, AO radius, motion blur) is needed to explain the colour change.

## What colour grading cannot explain

On the castle, colour grading alone barely reduces the error (17.0 → 15.9).

- The remaining difference is a **slight isotropic softening** of after.png. Blurring before.png with a mild 4-neighbour blur raises the correlation from 0.952 to 0.968 on the castle and from 0.977 to 0.984 on the character.
- The blur is the same in all directions, so it is **not motion blur**.
- Sharpness is already 0 in params.png, so it cannot go lower. This softening most likely comes from the anti-aliasing / TAA state, or from sharpening that was on when before.png was taken.
- The mortar between the castle stones is a little lighter in after.png. A lower Ambient Occlusion intensity could contribute, but the data cannot separate it from the blur. Keep AO as is.

Tools used: small Swift programs using CoreGraphics (region stats, least-squares grading fit, shift search, blur test). They are not committed.
