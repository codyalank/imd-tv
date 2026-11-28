# House TV — "Apple TV feel" for the Android fork

**For:** the Android House TV session (`feat/house-channel`, Kotlin/Compose).
**Source of truth:** the tvOS port, `feat/tvos` → `apple/HouseTV/UI/AppleFX.swift` (commit `2e1aa40`). Every number below is copied from that file.
**Goal:** keep the existing UI exactly as it is (layouts, colours, dp sizes, fonts, themes). Only change **how focus moves** and **what panels are made of**. Nothing gets re-laid out.

> Status: v1. On tvOS it is installed on the Living Room Apple TV and builds clean, but Cody hasn't signed off on it visually yet. Tune the numbers here, then mirror any change back into `AppleFX.swift` so the two apps stay identical.

---

## 1. The five effects

| # | Effect | What the user sees |
|---|---|---|
| 1 | **Focus lift** | The focused tile grows, floats on a soft drop shadow, and draws above its neighbours. |
| 2 | **Parallax tilt** | The focused tile tilts in 3D toward the direction you're moving, and shifts slightly. |
| 3 | **Specular sheen** | A soft diagonal glare across the focused tile that slides against the tilt. |
| 4 | **Springs** | Focus, panels and pages move on short, slightly bouncy springs. Never linear tweens or plain fades. |
| 5 | **Glass** | Menus, rails, overlays and info chips are frosted blur with a theme tint, a hairline light edge and a faint top highlight. |

---

## 2. Exact values

### Springs (SwiftUI `response`/`dampingFraction` → Compose `spring(dampingRatio, stiffness)`)
Compose stiffness for unit mass = `(2π / response)²`.

| Name | SwiftUI | Compose | Used for |
|---|---|---|---|
| `focus` | `spring(response: 0.30, dampingFraction: 0.72)` | `spring(dampingRatio = 0.72f, stiffness = 440f)` | lift/scale, shadow, sheen in/out, tilt release |
| `tilt` | `interactiveSpring(response: 0.18, dampingFraction: 0.86)` | `spring(dampingRatio = 0.86f, stiffness = 1200f)` | tilt following input |
| `page` | `spring(response: 0.38, dampingFraction: 0.88)` | `spring(dampingRatio = 0.88f, stiffness = 275f)` | screens, menus, panels appearing |

### Lift (scale when focused)
| Kind | Scale | Tilts? | Use on |
|---|---|---|---|
| `row` | **1.035** | no (except the guide channel cell, which does tilt) | list rows: menus, settings, rails, House list, sports tables, guide programme cells |
| `tile` | **1.08** | yes | buttons, nav tabs, search tiles, sports cards, overlay cards |
| `poster` | **1.10** | yes | movie/series posters, episode cards |

### Tilt / parallax
- Max rotation: **7°** on each axis (`rotationX = -ty * 7`, `rotationY = tx * 7`). `tx`/`ty` range from -1 to 1.
- Perspective: SwiftUI `perspective: 0.6`. In Compose use `cameraDistance = 8f * density` (about the same depth).
- Parallax shift: **4 dp** at full deflection (`translationX = tx * 4.dp`, `translationY = ty * 4.dp`).
- Only the **focused** element tilts. Everything else stays flat.

### Shadow (focused only)
- Black at **42 %** alpha, radius **16 dp**, y offset **11 dp**. Unfocused: no shadow.
- Compose: `shadowElevation` about 16 dp with `spotShadowColor = ambientShadowColor = Color.Black.copy(alpha = 0.42f)`. Animate it on the `focus` spring. Custom shadow colours need API 28+; below that it falls back to the default grey, which is fine.

### Sheen (focused only)
A linear gradient drawn **over** the content with additive blending (`plusLighter` → Compose `BlendMode.Plus`), clipped to the tile's shape:
- Colour stops: white **0 %** at 0 → white **20 %** at `0.42 - tx*0.18` → white **0 %** at `0.80 - ty*0.12`.
- Start point `(0.1 - tx*0.3, 0 - ty*0.3)`, end point `(0.9 - tx*0.3, 1 - ty*0.3)`. These are fractions of the tile size, top-left to bottom-right.
- It fades in and out with the focus.

### Corners
All focus/panel shapes use Apple's **continuous** corner. Compose has no squircle out of the box, so `RoundedCornerShape` with the same dp is fine. Don't change any radius.

### Glass
| Panel | Radius | Tint over the blur |
|---|---|---|
| Context menu dialog (`ContextMenu`) | 12 | `0xA6101A3A` |
| Category rail (`CategoryRail`, full height) | — | theme `panel` colour at 78 % + 1 dp white 12 % right edge |
| House: state box, info panel | 14 | `0x99101418` |
| House: banner | 20 | `0x99101418` |
| House: channel list (full height) | — | `0xB3101418` + 1 dp white 12 % right edge |
| Player: error box | 12 | `0x8C000000` |
| Player: clock chip | capsule | `0x66000000` |
| Player: number-entry box | 10 | `0x8C000000` |
| `InfoBar` | 20 | `0x991A1C24` |

Every glass panel also gets:
- an edge of 1 dp white at **14 %**;
- a top highlight: a vertical gradient from white **10 %** at the top to transparent halfway down;
- a drop shadow of black **35 %**, radius 24 dp, y 12 dp.

**On Android:** use the existing `Modifier.glass(shape, blur = true)` in `ui/theme/Glass.kt`. It already draws a pre-blurred backdrop copy (CPU box blur, done once per size), so it works on API 25 without `RenderEffect`. Change only its tint to the values above, and add the hairline edge and top highlight if it doesn't draw them already.

### Page and panel transitions
- **Pages:** the new page fades in while scaling from **0.98 → 1** on the `page` spring. The old page just fades out.
- **Menus:** the scrim fades, and the dialog fades while scaling from **0.94 → 1**.
- **Exception:** screens that show live video (Live guide with preview, the player, Sports with its preview pane, Multi-Watch) **cut instantly**. During a crossfade two screens would both hold the one player surface, and a `SurfaceView` can't be in two places. tvOS does the same.

---

## 3. Compose implementation sketch

One modifier that does lift + tilt + sheen + shadow + zIndex. **Put it in `FocusBox` (`ui/Common.kt`)** so nearly every focusable gets it automatically. `FocusBox` already knows `focused`.

```kotlin
// ui/AppleFx.kt
object AppleFx {
    val focus = spring<Float>(dampingRatio = 0.72f, stiffness = 440f)
    val tilt  = spring<Float>(dampingRatio = 0.86f, stiffness = 1200f)
    val page  = spring<Float>(dampingRatio = 0.88f, stiffness = 275f)
    enum class Lift(val scale: Float) { ROW(1.035f), TILE(1.08f), POSTER(1.10f) }
    const val MAX_TILT = 7f        // degrees
    val MAX_SHIFT = 4.dp
}

/** Direction the user is pushing, -1..1 per axis; see §4. App-wide, like tvOS's Tilt.shared. */
object Tilt { val x = mutableFloatStateOf(0f); val y = mutableFloatStateOf(0f)
    fun set(nx: Float, ny: Float) { x.floatValue = nx.coerceIn(-1f, 1f); y.floatValue = ny.coerceIn(-1f, 1f) }
    fun release() { x.floatValue = 0f; y.floatValue = 0f } }

fun Modifier.appleFocus(
    focused: Boolean,
    shape: Shape = RoundedCornerShape(8.dp),
    lift: AppleFx.Lift = AppleFx.Lift.TILE,
    tilts: Boolean = true,
): Modifier = composed {
    val d = LocalDensity.current
    val scale by animateFloatAsState(if (focused) lift.scale else 1f, AppleFx.focus, label = "lift")
    val elev  by animateFloatAsState(if (focused) 16f else 0f, AppleFx.focus, label = "shadow")
    val sheen by animateFloatAsState(if (focused) 1f else 0f, AppleFx.focus, label = "sheen")
    val tx by animateFloatAsState(if (focused && tilts) Tilt.x.floatValue else 0f, AppleFx.tilt, label = "tx")
    val ty by animateFloatAsState(if (focused && tilts) Tilt.y.floatValue else 0f, AppleFx.tilt, label = "ty")
    this
        .zIndex(if (focused) 1f else 0f)
        .graphicsLayer {
            scaleX = scale; scaleY = scale
            rotationX = -ty * AppleFx.MAX_TILT
            rotationY =  tx * AppleFx.MAX_TILT
            translationX = tx * AppleFx.MAX_SHIFT.toPx()
            translationY = ty * AppleFx.MAX_SHIFT.toPx()
            cameraDistance = 8f * d.density
            shadowElevation = elev * d.density
            this.shape = shape; clip = false
            spotShadowColor = Color.Black.copy(alpha = 0.42f)
            ambientShadowColor = Color.Black.copy(alpha = 0.42f)
        }
        .drawWithContent {
            drawContent()
            if (sheen > 0f) {
                val outline = shape.createOutline(size, layoutDirection, this)
                clipPath(Path().apply { addOutline(outline) }) {
                    drawRect(
                        brush = Brush.linearGradient(
                            0f to Color.White.copy(alpha = 0f),
                            (0.42f - tx * 0.18f) to Color.White.copy(alpha = 0.20f * sheen),
                            (0.80f - ty * 0.12f) to Color.White.copy(alpha = 0f),
                            start = Offset(size.width * (0.1f - tx * 0.3f), size.height * (0f - ty * 0.3f)),
                            end   = Offset(size.width * (0.9f - tx * 0.3f), size.height * (1f - ty * 0.3f)),
                        ),
                        blendMode = BlendMode.Plus,
                    )
                }
            }
        }
}
```

Apply it to the **visual** box: the one with the focus fill or border, not an outer wrapper with padding. On tvOS it goes right after the `.background(focus ? white : …)` of each element.

---

## 4. Tilt input on Fire TV (the one real difference)

On Apple TV the tilt follows the thumb on the Siri Remote's touch surface. tvOS feeds it the **travel left within the current swipe step** (`(translation - steps*step) / step`, step = 180 pt), so the tile leans toward its neighbour, then settles when focus hops. Any button press or lifting the thumb springs it back flat.

**Fire TV remotes have no touch surface,** so drive `Tilt` from the D-pad instead:
- **Key down** (←→↑↓) while something is focused: `Tilt.set(±0.45, 0)` or `(0, ±0.45)` toward the key.
- **Focus changes** (the new item gains focus), or key up: `Tilt.release()`.
- **Holding a key to scroll fast:** keep it set; it reads as momentum.
- **OK / Back / anything else:** `Tilt.release()`.

The result is the tvOS "lean then hop" on every D-pad press. The best place is one `onPreviewKeyEvent` at the root (`MainActivity`'s content), so no screen needs to change.

---

## 5. Where each effect goes (Android component → effect)

| Android | Effect |
|---|---|
| `FocusBox` (`ui/Common.kt`) | default `appleFocus(focused, lift = TILE)`; add `lift` and `shape` params so callers can override |
| `GuideGrid.kt` `GuideRow`: channel name cell | `ROW`, radius 5, **tilts**; keep its existing blue glow |
| `GuideGrid.kt`: focused programme cell | `ROW`, radius 4, no tilt |
| `vod/VodScreens.kt` `Poster` | `POSTER`, radius 8; the focus border becomes 1.5 dp white 90 % (was 2 dp solid) |
| `vod/VodScreens.kt` `Btn` | `TILE`, radius 6 |
| Episode cards (series detail) | `POSTER`, radius 8, same border change as `Poster` |
| VOD category rail rows | `ROW`, radius 5, no tilt |
| `TopNav` tabs (`ui/Common.kt`) | `TILE`, radius 15 |
| `ContextMenu` rows | `ROW`, radius 8, no tilt; the dialog itself → **glass** |
| `CategoryRail` | panel → **glass** (full-height variant) |
| `settings/SettingsScreen.kt` group list and `SettingRow` | `ROW`, radius 8, no tilt |
| Provider/setup form buttons | `TILE`, capsule shape |
| `search/SearchScreen.kt` `ChannelTile`, `ProgrammeTile` | `TILE`, radius 10 |
| `sports/SportsScreen.kt` `GameCard`, `Card`, chips/pills | `TILE`, radius 10 (pills 15) |
| `sports/` standings and table rows | `ROW`, radius 8, no tilt |
| `sports/MatchScreen.kt` `WatchCard` | `TILE`, radius 15 |
| `live/LiveOverlay.kt` `OverlayCard`, `RecentCard` | `TILE`, radius 6 |
| `house/HouseScreen.kt` `Row1` | `ROW`, radius 10, no tilt; state box, banner, info panel, list → **glass** |
| Player clock / number box / error box | **glass** |
| `InfoBar` | **glass** |
| Screen switching in `MainActivity` | `AnimatedContent` with `fadeIn(page) + scaleIn(0.98)` / `fadeOut`; **skip** Live, Player, Sports, Multi-Watch |
| `ContextMenu` appearance | scrim `fadeIn`, dialog `fadeIn + scaleIn(0.94)` on `page` |

Don't touch: the Xcube, Retro and Gamestation menu styles. They have their own focus language.

---

## 6. Performance on Fire TV sticks

- Only the **focused** element has a non-identity `graphicsLayer`, shadow and sheen. Never animate every item in a `LazyColumn`/`LazyRow`.
- `shadowElevation` is the most expensive part. If the Fire TV Stick Lite or 2nd-gen drops frames, cut it to 10 dp before removing anything else.
- `Modifier.glass` blurs once per size. Don't give glass panels an animated size; fade or scale them with `graphicsLayer` instead.
- Optional, only if needed: a Settings › Appearance "Motion effects" switch that turns the tilt and sheen off while keeping the lift.

---

## 7. Checklist for the Android session

- [ ] Add `ui/AppleFx.kt` (§3), wire `Tilt` from the root key handler (§4).
- [ ] Add `lift`/`shape` params to `FocusBox` and apply `appleFocus` inside it.
- [ ] Apply the per-component values from §5 (rows: no tilt; posters 1.10; tiles 1.08; rows 1.035).
- [ ] Poster/episode focus border: 2 dp solid white → 1.5 dp white at 90 %.
- [ ] Glass on the panels in §2, using the existing `Modifier.glass` with the listed tints.
- [ ] Page and menu transitions, with the live-video screens excluded.
- [ ] Check on the Fire Stick 4K (.182): smooth scrolling in the guide and the Movies grid.
- [ ] If any number changes, update `apple/HouseTV/UI/AppleFX.swift` on `feat/tvos` to match.
