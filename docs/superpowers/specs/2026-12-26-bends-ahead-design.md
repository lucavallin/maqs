# The bends ahead of a moving user: design

**Date:** 2026-12-26 · **Status:** accepted (2026-12-26); measured with a prototype on made-up trips, never on a road or a phone
**Builds on:** ADR 0008 (one corner definition), 0011 (curvature formulas), 0016 (`MaqsData` and the lookahead), 0037 (no size target for the curvature file), 0041 (`RoadMatcher`)
**Plan:** `docs/superpowers/plans/2026-12-26-bends-ahead.md`

## The question

A user moves along a road with the region's data on the device. Which bends come next, how far ahead, which way do they turn and how tight are they, early enough to be of use? The package reports the bends. Whether, when and how an app says anything about one is the app's.

## What exists

| Part | State |
|---|---|
| Which road, which way (`RoadMatcher`) | There. Says `unsure` or `offKnownRoads` instead of guessing. |
| The way on (`Roads.cornersAhead`) | There. Follows the road over way ends and junctions, guesses at a fork and says so. |
| The corners on it (`UpcomingCorner`) | There, but `minRadius` does not say how tight the corner is. |

`min_radius_m` is the radius of the circle through three points: the vertex before the corner, its apex, and the vertex after it. On a road the vertices before and after a hairpin are often far down the straights, so the circle is far too wide. A corner is also found on one OSM way at a time, so a bend where one way ends and the next begins is cut in two.

Drawn arcs between two straights, with vertices as a careful mapper leaves them (the line within 1.5 m of the road), 300 of each; the median and the range from the 10th to the 90th percentile:

| The road | Published `min_radius_m` | Over the tightest 45° (the pick) |
|---|---|---|
| 12 m, 180° | 81 (78–192) | 11 (9–12) |
| 20 m, 180° | 85 (82–153) | 18 (15–19) |
| 20 m, 90° | 88 (26–119) | 20 (16–22) |
| 30 m, 90° | 104 (58–127) | 29 (27–32) |
| 64 m, 120° | 115 (79–132) | 60 (55–63) |
| 100 m, 60° | 189 (130–227) | 99 (90–106) |
| 150 m, 45° | 237 (140–309) | 153 (128–171) |

In two published regions, 2,655 bends under 60 m and over 45° along made-up trips: the stored radius is in the median 1.7 times the one measured on the line, over twice it for 37.6 % and over 100 m for 4.6 %. For 4.6 % there is no corner in the file at all, and 16.3 % lie across the end of a way.

So the road and the way on are known. The bend is what is missing.

## Approaches

**A. New corners in the files.** The pipeline measures each bend better and stores radius and angle. Little work on the device. But every region has to be rebuilt under a new format version, an installed region says nothing until it is updated, and a corner still ends where its way ends.

**B. Bends from the line of the road ahead, on the device (the pick).** The lookahead already reads the geometry of every way it walks. It joins those lines into one and finds the bends on that. It works with every file published so far, joins bends over way ends, and costs under a tenth of a millisecond a fix.

**C. The stored corners with a rule on top,** such as a wider limit for a corner with a small apex. Nothing to build, but a 12 m hairpin and an easy 80 m bend carry the same number, and no rule tells them apart. In the measurements below it misses seven in ten of the bends at 30 km/h, and at 90 km/h it reports over 200 bends in 100 km that need no slowing down.

B. If another reason brings a new format version, A can follow and save the device the work.

## How a bend is found

On one line of coordinates, from 80 m behind the user to 150 m past the distance asked for:

1. Vertices closer than 5 m are merged, as in the published formula.
2. Each vertex speaks for the road near it: half the way to each neighbour, and no further than an arc drawn to within 1.5 m of the road can reach, which is `2 × 1.5 / sin(turn / 2)` metres on each side. This is what keeps the straights out of a hairpin. The first and the last vertex of a bend speak for no more road outside it than inside: where an arc meets a straight the line turns little, and by the first half of the rule alone that vertex would take up to 55 m of the straight into the bend.
3. Vertices that turn the same way with a radius under 500 m, less than 20 m of straight road apart, are one bend. A turn of under 10° the other way does not end it, when it is smaller than the turn on either side of it: one misplaced vertex draws that.
4. `angle` is the whole turn, less those small ones. `radius` is measured over the shortest stretch that turns 45°, or over the whole bend when it turns less. A single vertex is too little, since it is as good as its placing; the whole bend is too much, since a long bend that tightens at its end would hide the tight part.
5. A vertex that turns 170° or more is a line that doubles back, not a bend.

## What a bend says

| Value | Meaning |
|---|---|
| `turn`, `angle` | left or right in the direction of travel, and degrees from start to end |
| `radius` | metres, over the tightest 45° |
| `entry`, `tightest`, `exit` | metres ahead along the road; `entry` is negative inside the bend |
| `coordinate`, `segment` | where the tightest part is |
| `vertexCount` | how many points draw it: one or two is weak evidence for the radius |
| `setting` | on the road, at a junction (a turning and not a bend), or on a roundabout |
| `afterFork` | at or past a junction where the way on was guessed, so the turning made there too |

These are the certainties the data has: evidence for the shape, and whether the way there is known. There is no single percentage, because nothing measured here would give one meaning. How sure the matcher is stays its own answer: it gives a road only when that clearly beats the others.

`Lookahead` gains `bends`, beside `corners`. `corners` and `minRadius` stay as they are, and their documentation says what they are not.

## Matching, case by case

| Case | What happens |
|---|---|
| Position, heading, speed, accuracy | ADR 0041 as it is. A fix worse than 50 m changes nothing. |
| Parallel roads | `unsure` until they part, or wrong when the error is about the distance between them (table below). |
| Junctions | See the next section. |
| Tunnels and other gaps | The matcher repeats its last answer for at most 30 s after a fix and gives none without one. An app can go on along `path` at the last speed. The files have no tunnel tag, so nobody is told that a gap is coming. |
| U-turns | The matcher follows after some fixes; bends then come from the other direction. |
| Streets the files leave out | Residential, service and unpaved roads aren't there. The answer is `offKnownRoads` and there are no bends. |

## At a junction

Three choices were measured: say nothing past the first fork, follow the likeliest way, or follow every way on.

- **The likeliest way is the default.** Against saying nothing past a fork it announces 4 points more of the bends in time at 60 km/h, for 2 more false ones in 100 km.
- **Bends past a fork carry `afterFork`,** so an app that wants the quieter version leaves them out.
- **Every way on is not offered.** For a user who keeps to the road it adds nothing and brings 80 false bends in 100 km instead of 11. For one who turns off anywhere it is better (96.2 % in time against 93.9 %), at twice the false ones. Trips like that are the worst case, not the usual one.

## How far ahead

A user needs time to notice, and road to slow down. With v the speed that can have been reached by then, v_b the speed in the bend and b the braking:

> distance = v × (reaction + the age of the fix + the wait for the next) + (v² − v_b²) / 2b

The prototype uses 2.5 s + 2 s and 3 m/s², across the bend too, and for v **the current speed plus 5 m/s**. With the current speed alone, 53 % of the hairpins on a pass road were announced half a second late at 60 and 90 km/h, because the user speeds up between two of them. These numbers are the prototype's; the package has none of them.

| Speed | Bend of 12 m | Bend of 60 m |
|---|---|---|
| 30 km/h | 84 m | 60 m |
| 60 km/h | 170 m | 146 m |
| 90 km/h | 279 m | 255 m |
| 130 km/h | 461 m | 437 m |

The default of 1,000 m is more than enough. An app that asks for less saves time.

## Measured

The prototype is `Tests/MaqsDataTests/BendsAhead/`. It is in the test target because it needs the package's internal road graph and walk, a test target is never part of a product, and `QueryMeasurement` is already there for the same reason. It is off unless an environment variable asks for it, and its header has the command.

**The trips.** Roads of Trentino-Alto Adige and Friuli-Venezia Giulia from the published `data-2026-12`, starts picked by curvature score so that most roads bend. 100 trips and 700 to 800 km a row. A fix a second, a course that lags in bends, 4° of error on it. "Drifting" errors change over about 20 s, as real ones do; 5 m is open sky and 10 m is a valley, for each axis. A bend counts when it turns 30° or more and the user must slow down for it by a tenth or more. "In time" is 2.5 s before the brakes. "False" is a bend that isn't on the trip at all. The true bends are those the same rule finds on the undisturbed line, so the figures say how well a bend is known in advance, not whether the rule is right, and they lean against the stored corners. Turnings at a junction, roundabouts, bends due in the first 15 s and bends in the last 50 m don't count.

**The pick, a user who leaves the likeliest way at every tenth junction:**

| Error | Speed | Right road | Wrong road | In time | Late | Missed | False in 100 km: past a fork / wrong place |
|---|---|---|---|---|---|---|---|
| 10 m drifting | 30 | 91.9 % | 1.4 % | 94.7 % | 2.3 % | 3.0 % | 1.5 / 14.5 |
| | 60 | 89.2 % | 1.8 % | 93.7 % | 3.3 % | 3.0 % | 5.2 / 20.2 |
| | 90 | 88.6 % | 2.0 % | 94.2 % | 3.0 % | 2.8 % | 7.4 / 25.3 |
| 5 m drifting | 30 | 95.5 % | 0.4 % | 97.4 % | 1.1 % | 1.5 % | 1.5 / 3.7 |
| | 60 | 94.4 % | 0.6 % | 96.3 % | 1.9 % | 1.8 % | 5.2 / 5.6 |
| | 90 | 93.7 % | 0.6 % | 96.9 % | 1.7 % | 1.4 % | 7.3 / 6.7 |
| 5 m, new each second | 30 | 97.7 % | 0.2 % | 98.3 % | 1.0 % | 0.7 % | 1.2 / 4.3 |
| | 60 | 96.5 % | 0.3 % | 98.5 % | 1.0 % | 0.5 % | 5.2 / 5.7 |
| | 90 | 96.0 % | 0.3 % | 98.4 % | 1.2 % | 0.4 % | 8.0 / 6.5 |

The rest of "right road" is `unsure` or `offKnownRoads`. There were 1,201 bends to announce at 30 km/h, 3,328 at 60 and 4,029 at 90. On top of the false ones, 2 to 7 real bends in 100 km were announced that needed no slowing down, and up to 5 were announced twice. The late ones were 1 to 3 s late at the median and 3 to 7 s at the 90th percentile.

**The other sources, 5 m drifting, the same trips:**

| Source | Speed | In time | Missed | False in 100 km | Needless in 100 km |
|---|---|---|---|---|---|
| Stored corners (C) | 30 | 28.7 % | 69.9 % | 1.4 | 3 |
| | 60 | 81.4 % | 16.1 % | 6.4 | 73 |
| | 90 | 94.3 % | 3.6 % | 16.4 | 237 |
| Up to the first fork | 30 | 94.7 % | 2.3 % | 4.8 | 3 |
| | 60 | 92.6 % | 2.9 % | 9.2 | 3 |
| | 90 | 92.2 % | 2.4 % | 10.8 | 4 |
| Every way on | 30 | 97.5 % | 1.5 % | 35.5 | 24 |
| | 60 | 95.9 % | 2.5 % | 79.6 | 25 |
| | 90 | 96.4 % | 2.2 % | 105.9 | 16 |

**A user who takes any way on with the same chance** (the pick, 60 km/h): 96.4 % in time with 5 m new each second, 93.9 % drifting, 90.4 % with 10 m drifting, and 19, 22 and 37 false in 100 km.

**With every fifth minor road taken out of the file,** 5 m drifting and any way on, one region: 89.4 / 89.8 / 90.0 % in time at 30 / 60 / 90 km/h. While on such a road, a known one was named for 3.3 to 4.3 % of the fixes, which gave 2 to 12 false bends in 94 km.

**Drawn roads where it is hard,** 40 trips each. One number stands for every speed unless given:

| Scene | 5 m drifting, in time | 10 m drifting, in time | What goes wrong |
|---|---|---|---|
| A bend 150 m after 400 m without a fix, 90 km/h | **0 %**, 1.6 s late | **0 %**, the same | It was due in the gap. At 30 and 60 km/h 97.5 to 100 %. |
| The same after 1,200 m without a fix | 97.5 / 85 / **0 %** | 97.5 / 85 / **0 %** | The same. Going on along `path` gives 97.5 to 100 % for the short gap at constant speed, and nothing for the long one, which outlasts the 30 s. |
| Hairpins of 12 m, 150 m apart, 24 m between the legs | 96 / 94 / 94 % | **87 / 83 / 79 %** | At 10 m the wrong leg is named for 6 to 7 % of the fixes, with **77 to 95 false in 100 km**. |
| On a road that bends away from a straight one 20 m beside it | 100 % | **82.5** / 95 / 97.5 % | 17.5 % missed at 30 km/h: the straight road was named until they part. |
| On the straight one of the two | no false ones | 0 to 1.8 false in 100 km | |
| A hairpin across the end of a way | 100 % | 100 % | The stored corners report it twice. |
| Turning round 500 m after a hairpin | 98.8 to 100 % | 98.8 to 100 % | |

**How far off the distance to the bend was:** 3 to 4 m median and 9 m at the 90th percentile with 5 m, 7 and 17 to 19 m with 10 m. The 99th percentile is 14 to 50 m, and up to 320 m for a user who takes any way on, where the bend was first announced on another road.

**Time per fix,** a Mac, release build, whole regional files: the matcher 0.03 to 0.06 ms on average (99th percentile up to 0.6), the way on with its bends 0.05 to 0.10 ms (up to 0.7). Of a lookahead of 1,000 m from 3,000 places in each region the bends are a small part: 0.21 and 0.27 ms at the median without them, 0.25 and 0.31 ms with them, and 1.4 to 1.7 ms at the 99th percentile either way. The Mac was busy with other work, and single calls of 20 to 490 ms are in many runs. The whole test process used 16 to 39 MB. A phone was not measured.

**The ends of a bend, before and after.** The first version of the rule let the first and the last vertex of a bend speak for as much road outside it as any other vertex, up to 55 m of straight. So a short tight bend read as a wide one. Both versions on the same trips, against bends found on the undisturbed line with the rule above, so the figures lean to the new one:

| Error, a user who mostly keeps to the road | Speed | In time, before → now | Missed | Needless in 100 km | False in 100 km: past a fork | False: wrong place |
|---|---|---|---|---|---|---|
| 10 m drifting | 30 | 88.6 → 94.7 % | 7.1 → 3.0 % | 14.2 → 6.5 | 1.6 → 1.5 | 14.9 → 14.5 |
| | 60 | 85.5 → 93.7 % | 8.1 → 3.0 % | 10.6 → 5.5 | 4.6 → 5.2 | 20.2 → 20.2 |
| | 90 | 91.8 → 94.2 % | 4.5 → 2.8 % | 14.9 → 4.6 | 10.2 → 7.4 | 26.3 → 25.3 |
| 5 m drifting | 30 | 91.3 → 97.4 % | 5.0 → 1.5 % | 11.3 → 3.2 | 1.7 → 1.5 | 4.3 → 3.7 |
| | 60 | 87.8 → 96.3 % | 6.9 → 1.8 % | 7.9 → 3.2 | 4.9 → 5.2 | 6.0 → 5.6 |
| | 90 | 94.3 → 96.9 % | 3.5 → 1.4 % | 14.0 → 3.7 | 10.1 → 7.3 | 6.9 → 6.7 |
| 5 m, new each second | 30 | 92.2 → 98.3 % | 5.0 → 0.7 % | 10.1 → 2.4 | 1.5 → 1.2 | 4.4 → 4.3 |
| | 60 | 89.5 → 98.5 % | 5.7 → 0.5 % | 7.4 → 2.6 | 4.9 → 5.2 | 5.7 → 5.7 |
| | 90 | 95.6 → 98.4 % | 2.6 → 0.4 % | 12.1 → 1.5 | 9.7 → 8.0 | 5.7 → 6.5 |

What got worse, over all the trips measured: at 60 km/h 0.3 to 0.6 more false bends past a fork in 100 km (up to 1.1 for a user who takes any way on), and with 5 m of error up to 0.8 more in the wrong place in five of the rows at 60 and 90 km/h (1.0 with roads taken out). On the hairpins 150 m apart, 1 to 5 of 280 to 320 more were late or missed at 30 km/h with 10 m and at 90 km/h with either error. Everything else is as it was or better.

## Missed against false

A false bend costs trust, a missed one costs more, so where the two pull apart the default leans to reporting: the likeliest way past a fork, marked. The prototype also carries the last answer on for 3 s when the matcher becomes unsure, as an app can. That gains little: 93.2 % in time instead of 92.7 %, for 0.7 more false ones in 100 km (one region, 60 km/h, 10 m). The lever against most of the rest is the receiver's error, which an app has with every fix: at 10 m there are more than twice as many false bends as at 5 m. An app can hold back when `accuracy` is poor, and by `afterFork`, `setting`, `angle`, `radius` and `vertexCount`.

An app asks once a second and has to know a bend again. The place of the tightest part can move when more of the road comes into view, so two answers mean the same bend when the turn is the same and the spans from `entry` to `exit`, less the road travelled in between, overlap by more than half of the shorter of the two. The shorter counts because behind the user only their own way is looked at: a bend across the end of a way is cut to what is left of it when the user crosses.

## The data

- **Nothing changes for this.** The bends come from `segments`, which every published file has.
- **`min_radius_m` keeps its meaning in version 1.** The text in `docs/data-format.md` is normative and installed files hold it, so the same column with other numbers would be two meanings under one name. A published release is never overwritten.
- **In a version 2, whenever one is due,** `min_radius_m` should mean the radius over the tightest 45°, beside a new `angle_deg`, by the method above. The compatibility rule applies: a new `layer_schema_version`, old readers served by the old file for one release, the lookahead reading both.
- **Or version 2 drops the corners.** With their index and R*Tree they are 64 % of the curvature file of Trentino-Alto Adige (20 of 31 MB) and 53 % of Friuli-Venezia Giulia's (12 of 23 MB). That removes `RoadSegment.corners`, a public API, so it needs a deprecation first.
- **A `tunnel` column** would let an app know that a gap is coming. It can be added in the same version.

## Limits

- **The truth is the map.** The trips run on the same lines the bends are read from. How far those lines are from the real road is not measured. On drawn arcs with 3 m of drawing error a 12 m hairpin reads 9 m (6–12) and a 150 m bend anywhere from 9 to 188 m: a badly drawn road gives a bend that isn't there.
- **Where a bend begins is a guess of a few metres.** `entry` is 3 to 5 m early on a 20 m arc and about 13 m on a 100 m arc drawn with few points; `exit` is as much late.
- **A short bend reads wide.** Under 45° the radius is that of the whole bend, with those metres of straight in it: 30 m for an arc of 20 m and 30° with a point every 6 m, and 46 m in the median when it is drawn to within 1.5 m, which leaves it two points.
- **A wide bend drawn with few points can fall apart.** The limit of 20 m between two bends is measured from the ends, which reach less far than they did. Of drawn bends of 150 m and 120°, to within 1.5 m of the road, 22 % lose over a fifth of their angle, against 8 % with the first version of the rule. Each part still carries its own radius.
- **No recorded trip.** Receiver errors are made up, and errors of more than 10 m, as under trees and between houses, were not tried.
- **No phone:** neither time nor battery.
- **How users choose at a junction** is assumed.
- **A radius is not a speed.** The files know nothing of the surface's state, width, camber, sight or slope.
- **A bend on a road the files leave out is never announced.**

## Open questions

1. Is a version 2 of the curvature layer wanted at all, and if so with better corners or without them? Nothing here waits for it.
2. The next step after the plan is a real trip with a phone. Which one, and whose recording may be used, is the owner's to say.
