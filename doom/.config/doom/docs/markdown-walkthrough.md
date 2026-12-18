# Markdown preview walkthrough

Open this file in graphical Doom Emacs. Press `Esc` to start in Evil normal mode.
In a shortcut such as `, b`, press the comma and then the letter.
After a test edit, press `Esc` and then `u` to undo it.

For a quick test, try the first four sections. They cover the preview, tables, Mermaid and code blocks.

## 1. Read without revealing markup

The **ridge trail** starts at _sunrise_. Meet at ~~gate 2~~ gate 3 with the `trail-map` app open.
See the [Markdown configuration](../config.org) for the full list of shortcuts.

1. Move across the first sentence with `w`. The formatting stays visible without the Markdown markers.
2. On **ridge trail**, press `i`. The asterisks appear around the words.
3. Press `Esc`. The markers disappear again.
4. Press `, t r`. Move across the sentence again. The source now follows the cursor in normal mode.
5. Press `, t r` again to return to the rendered view.

## 2. Edit a whole table

1. Move through the table in normal mode. Look for a blue header, muted borders and alternating row colors.
2. Narrow the window. The notes wrap inside their cells.
3. On the Lake row, press `RET`. The entire table opens in insert mode without a new line.
4. Press `Tab` and `Shift+Tab` to move between cells.
5. Press `Esc` to restore the table. Try `, b` on another row.

| Trail | Distance | Status | Notes |
|:------|---------:|:------:|:------|
| Ridge | 8 km | Open | Start early for the best view of the valley. |
| Lake | 5 km | Open | The boardwalk crosses the marsh before the path turns east toward the picnic area. |
| Pines | 3 km | Closed | The crew is replacing a bridge. |
| Falls | 12 km | Open | Bring water for the climb back to the ridge. |

Optional: In normal mode, press `, T t` on a row to transpose the table. Press `u` to restore it.

## 3. Edit a Mermaid diagram

1. Move onto the diagram. It stays visible while you browse.
2. Press `, b`. Look for colors on `flowchart`, `TD`, the arrows and the comment.
3. Change `Lake` to `Falls`. Press `Esc` and give the preview a moment to update.
4. Press `u` to restore the original route.

```mermaid
flowchart TD
    %% Choose a route for the morning
    A[Trailhead] --> B{Clear sky?}
    B -->|Yes| C[Ridge]
    B -->|No| D[Lake]
    C --> E[Cabin]
    D --> E
```

Try `RET` on this second diagram. Press `Esc` without typing. The diagram returns without a blank line.

```mermaid
sequenceDiagram
    participant H as Hiker
    participant R as Ranger
    H->>R: Is the ridge open?
    R-->>H: Yes, until sunset
```

## 4. Compare code and draft highlighting

Use `, n` and `, N` to jump between blocks. Look for a subtle background and a connected border.
The language label and the border use the same palette as the rest of the page.

### A draft you can copy

The first block has no language tag. Look for bold words, a link and inline code.
The punctuation stays visible so you can copy the original Markdown.
Narrow the window to see the long line wrap inside the border.

```
Hi **team**, the [trail guide](https://example.org/trails) is ready.
Bring `trail-map` and a spare battery. We will take the boardwalk across the marsh and stop for lunch at the cabin on the north shore.
- **Meeting point:** Gate 3
- **Departure:** 07:30
```

The `text` block uses the same first line. It stays plain, and the URL does not act as a button.

```text
Hi **team**, the [trail guide](https://example.org/trails) is ready.
```

### Language colors

Compare the keywords, names and strings in these examples. Emacs can use the installed modes without asking you to install grammars.

```kotlin
fun greeting(trail: String) = "Welcome to $trail"
```

```python
def walking_minutes(distance_km, speed_kmh=4):
    return round(60 * distance_km / speed_kmh)
```

```json
{"trail": "Ridge", "distanceKm": 8, "open": true}
```

### Two identical blocks

Look at `SELECT` and `AS` in both blocks. Both copies need the same colors.

```sql
SELECT 'Ridge' AS trail, 8 AS distance_km;
```

```sql
SELECT 'Ridge' AS trail, 8 AS distance_km;
```

## 5. Preview a formula as you type

At a speed of $4\,\mathrm{km/h}$, the ridge walk takes two hours.

$$
t = \frac{8\,\mathrm{km}}{4\,\mathrm{km/h}} = 2\,\mathrm{h}
$$

1. Press `i` on the large formula. Look for a live preview below the source.
2. Change `8` to `12`. Pause briefly. The preview updates, but MathJax does not recalculate the answer.
3. Press `Esc` and then `u`. The centered formula returns to its original values.
4. Press `i` on the small formula in the sentence. Inline math shows only its source during editing.
5. Press `Esc`. Use `, m r` to refresh the formulas.

If a formula fails, press `, m e` on it to see the error.
Optional: Press `, m s` to stop the MathJax worker. A new, uncached formula starts it again.

## 6. Toggle a local image

![Two pine trees beside a mountain lake at sunrise](trail.svg)

Press `, t i` to hide the landscape. Press it again to restore the image.
The image comes from the same folder as this file.

## 7. Try tasks and list editing

1. In normal mode, press `RET` on the first task to check it. Press `RET` again to uncheck it.
2. On the last task, press `A` and then `RET`. The new task starts unchecked.
3. Press `Tab` to nest it. Press `Shift+Tab` to move it back.
4. Press `RET` on the empty task to end the list.

- [ ] Pack the map
- [ ] Fill the bottles
  - [x] Rinse the spare bottle
- [x] Charge the headlamp

In insert mode, use `Shift+RET` for a continuation line without a new bullet.

### Renumber a list

In normal mode, press `, r` on the bridge line. The numbers change from `1, 4, 7` to `1, 2, 3`.
Press `u` once to restore the original numbers.

1. Leave the cabin.
4. Cross the bridge.
7. Follow the ridge.

## 8. Fold headings and compare themes

Press `Tab` on the next heading to fold its contents. Repeat until all levels appear again.
Compare the heading sizes. The markers stay the same size as the body text.

### Field notes

The route starts beside the lake.

#### North shore

Follow the path through the pines.

##### Lookout

The last bend overlooks the valley.

###### Bench

Stop here for a break.

## 9. Return to reading

1. Press `SPC t u` to change themes. Revisit the table, diagrams and code blocks. Press it again to switch back.
2. Press `, t a` twice to turn the live preview off and back on.
3. Press `SPC t m` to enter read-only mode. Press it again to return to editing.

If you have unsaved test edits, use `M-x revert-buffer` to reload the saved walkthrough.
