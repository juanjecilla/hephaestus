# Profile notes: extra UI guidance, CSS tips, and tools

Beyond the five videos and the roundup thread, gkurt's public profile contains useful UI advice and a run of "little-known CSS" tips. These are **supporting material**, not extra slop rules. Canonical rules cite the principle IDs (`P01`–`P16`) where relevant.

All links are canonical `x.com` URLs. Dates and wording are from the public mirror read on 2026-12-29; see the coverage note in [sources.md](sources.md).

## Principles and design advice

| ID | Date | Note | Source |
| --- | --- | --- | --- |
| P01 | 2026-12-25 | Rules should not be followed blindly. They are for autopilot UI that no one checked; the UI should carry the developer's intention. Iterate instead of expecting a one-shot. | [x.com](https://x.com/gkurttech/status/2136450147450065205) |
| P02 | 2026-12-24 | A left border on table rows, calendars, or similar separators can be fine. The slop is the colored left-border accent on cards and rounded elements. | [x.com](https://x.com/gkurttech/status/2136107670340083953) |
| P03 | 2026-12-24 | Maximalism is a valid direction, but nobody wants to read AI-generated text. Rewrite the copy or choose minimalism. | [x.com](https://x.com/gkurttech/status/2136205937102774410) |
| P04 | 2026-12-27 | Sparkles are a lazy 2024-era shorthand for "AI"; it is associated with slop. Pick an icon that says what the action does. | [x.com](https://x.com/gkurttech/status/2137123155814608901) |
| P05 | 2026-12-27 | Put the strongest point first because people scan from the top and leave early — an inverted pyramid, and it applies to UI too. | [x.com](https://x.com/gkurttech/status/2137154472556077559), [NN/g](https://www.nngroup.com/articles/inverted-pyramid/) |
| P06 | 2026-12-29 | Game UI principles are similar but rules differ by genre; use the Game UI Database for inspiration. | [x.com](https://x.com/gkurttech/status/2137938932817944916), [Game UI Database](https://www.gameuidatabase.com) |
| P07 | 2026-11-14 | LLMs often put examples in input `placeholder` text, which makes it look like the field is already filled. Prefer a clear label and real format help. | [x.com](https://x.com/gkurttech/status/2121653951695061125) |
| P08 | 2026-11-09 | Generated color systems still need a human or agent check that the result actually looks good. | [x.com](https://x.com/gkurttech/status/2119764930148667767) |
| P09 | 2026-11-01 | `text-wrap: balance` for headings and `text-wrap: pretty` for paragraphs. | [x.com](https://x.com/gkurttech/status/2116847725408895086) |
| P10 | 2026-08-08 | Motion is a budget: animate state changes that need explanation, not everything that appears. | [x.com](https://x.com/gkurttech/status/2086157130294309325) |
| P11 | 2026-05-07 | Inter's contextual alternates can shift `@` after a digit; `font-variant-ligatures: no-contextual` / `calt` off is the fix when it happens. | [x.com](https://x.com/gkurttech/status/2052487638246998512) |
| P12 | 2025-06-11 | Consistent line spacing with `line-height: round(up, 1.32em, 12px)`. | [x.com](https://x.com/gkurttech/status/1932797356216406474) |
| P13 | 2026-09-02 | Name UI concepts precisely before prompting an agent. [vocab.design](https://vocab.design) has live demos of terms; e.g. [diegetic interface](https://vocab.design/diegetic-interface). | [x.com](https://x.com/gkurttech/status/2095137587941773466), [x.com](https://x.com/gkurttech/status/2132435242325774821) |
| P14 | 2026-10-21 | Truncation deserves real handling: middle ellipsis, keeping important parts of paths/logs, search, and accessibility. [floating-ellipsis](https://github.com/gkurt/floating-ellipsis) explores this. | [x.com](https://x.com/gkurttech/status/2112908008900403358) |
| P15 | 2026-10-23 | Layout verification can be formal: check overflow/overlap across sizes and text lengths, not just sample screenshots ([yoga-prove](https://github.com/gkurt/yoga-prove) work). | [x.com](https://x.com/gkurttech/status/2113660116717207877) |
| P16 | 2026-10-25 | Deterministic checks still matter; visual taste and provable geometry are complementary. | [x.com](https://x.com/gkurttech/status/2114367436866687405) |

## CSS and browser technique series

These are craft tips from the profile. Apply them when they fit the project; they do not override the canonical rules. Motion/scroll/filter effects still follow the motion budget and reduced-motion settings.

| ID | Date | Technique | Source |
| --- | --- | --- | --- |
| C01 | 2025-06-11 | `round(up, 1.32em, 12px)` for consistent line-height rhythm. | [x.com](https://x.com/gkurttech/status/1932797356216406474) |
| C02 | 2026-04-29 | Simple parallax with `perspective` and `translateZ`. | [x.com](https://x.com/gkurttech/status/2049466658868142545) |
| C03 | 2026-10-31 | `:nth-child(An+B of selector)` selects among matched elements, unlike `:nth-child()`/`:nth-of-type()`. | [x.com](https://x.com/gkurttech/status/2116432653138145634) |
| C04 | 2026-11-01 | `text-wrap: balance` for headings; `text-wrap: pretty` for paragraphs. | [x.com](https://x.com/gkurttech/status/2116847725408895086) |
| C05 | 2026-11-03 | Stagger with `animation-delay: calc(sibling-index() * 70ms)`. | [x.com](https://x.com/gkurttech/status/2117575754628128915) |
| C06 | 2026-11-04 | `linear()` easing for spring/bounce curves a cubic-bezier cannot express. | [x.com](https://x.com/gkurttech/status/2117947233278595319) |
| C07 | 2026-11-05 | Compose `ray()`, `sibling-index()`, and `linear()` for a springy radial menu. | [x.com](https://x.com/gkurttech/status/2118278870147399957) |
| C08 | 2026-11-06 | Mix gradients in `oklch` so opposing colors do not pass through grey. | [x.com](https://x.com/gkurttech/status/2118647648333013122) |
| C09 | 2026-11-07 | `color-mix()` derives hover/soft shades from one brand token (use sparingly; see the color rules). | [x.com](https://x.com/gkurttech/status/2118993336044228758) |
| C10 | 2026-11-08 | Relative color syntax adjusts individual channels of a color token. | [x.com](https://x.com/gkurttech/status/2119403045704372268) |
| C11 | 2026-11-09 | `contrast-color()` derives button text color; blending it back can soften contrast, so verify WCAG contrast. | [x.com](https://x.com/gkurttech/status/2119750821944377516) |
| C12 | 2026-11-10 | `accent-color` themes native controls; `scrollbar-color` colors scrollbar thumb/track. | [x.com](https://x.com/gkurttech/status/2120040045402812842) |
| C13 | 2026-11-11 | `scrollbar-gutter` reserves scrollbar space to avoid layout shift. | [x.com](https://x.com/gkurttech/status/2120415227221328132) |
| C14 | 2026-11-12 | `scroll-snap-type` + `scroll-snap-align` for predictable snapping. | [x.com](https://x.com/gkurttech/status/2120770568475599138) |
| C15 | 2026-11-13 | `scroll-padding` / `scroll-margin` keep snapped content clear of edges and sticky headers. | [x.com](https://x.com/gkurttech/status/2121145036125450331) |
| C16 | 2026-11-14 | Mandatory snapping suits carousels; proximity suits long content where people stop midway. | [x.com](https://x.com/gkurttech/status/2121562958589239668) |
| C17 | 2026-11-15 | `scroll-snap-stop` controls whether a fast flick can skip snap points. | [x.com](https://x.com/gkurttech/status/2121882792477016408) |
| C18 | 2026-11-16 | `scroll()` drives animations from scrollbar progress. | [x.com](https://x.com/gkurttech/status/2122222357443989782) |
| C19 | 2026-11-17 | `view()` drives animations from an element's position in its scroll container. | [x.com](https://x.com/gkurttech/status/2122638812736029133) |
| C20 | 2026-11-18 | `animation-range` chooses the entry/contain/exit/cover portion of a scroll timeline. | [x.com](https://x.com/gkurttech/status/2122947160610115866) |
| C21 | 2026-11-21 | Parallax images with `view()`. | [x.com](https://x.com/gkurttech/status/2124074346431799299) |
| C22 | 2026-11-22 | Scroll timelines fade scroll-container edges only where more content exists. | [x.com](https://x.com/gkurttech/status/2124450831303090459) |
| C23 | 2026-11-25 | `overscroll-behavior: none` stops page bounce on app-like pages; restore `auto` for coarse pointers so pull-to-refresh stays available. | [x.com](https://x.com/gkurttech/status/2125547458994360664) |
| C24 | 2026-11-26 | `overscroll-behavior: contain` stops scroll chaining from a panel to the page behind it. | [x.com](https://x.com/gkurttech/status/2125875215829803461) |
| C25 | 2026-11-29 | `border-image` draws 9-slice borders from an image, gradient, or SVG. | [x.com](https://x.com/gkurttech/status/2127002738315653583) |

## Tools and references mentioned

| Tool | What it is for |
| --- | --- |
| [vocab.design](https://vocab.design) | Visual dictionary of design/UI terms with live demos; use before prompting. |
| [floating-ellipsis](https://github.com/gkurt/floating-ellipsis) | Headless text truncation and middle-ellipsis handling. |
| [yoga-prove](https://github.com/gkurt/yoga-prove) | Layout verification across sizes/text lengths, based on the Yoga layout engine. |
| [deictic](https://github.com/gkurt/deictic) | Alt-click page annotations/recordings for an agent; useful for visual review handoff. |
| [Game UI Database](https://www.gameuidatabase.com) | Inspiration library for game interfaces. |
| [NN/g inverted pyramid](https://www.nngroup.com/articles/inverted-pyramid/) | Why the strongest point goes first. |
| [Mobbin](https://mobbin.com), [Figma](https://figma.com), [Paper](https://paper.design), [Subframe](https://subframe.com) | Real-product research and design surfaces recommended in the gwevans rule set. |

Tool names are recorded as discovery pointers, not bundled dependencies. Check each repository's license and current status before adding it to a project.
