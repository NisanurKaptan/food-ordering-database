# Demo video (silent, with on-screen titles)

The assignment asks the video to show five things:

1. `build.sh` on an empty database
2. the tests
3. two procedures
4. one concurrency experiment
5. one denied permission

The video has no narration. Run `demo/run_demo.sh` and record the terminal.
Before each part the runner clears the screen and prints a title, with what the
part shows and what to look at. Then it waits for Enter. You control the pace:
press Enter when the viewer has had time to read.

`demo/run_demo.sh --auto` needs no Enter: every screen stays for a fixed time
(10–15 s for titles and results, 10 s between the steps of the psql scripts).
The whole run then takes about 3 min 20 s. The recorded video was made this way.

Without the waits the runner takes about 30 seconds. With reading time the
video comes to about 5–7 minutes; the limit is 8.

| Part | What runs | Assignment item |
| --- | --- | --- |
| Title | Project, and the list of the five parts | — |
| 1/5 | `dropdb`, `./build.sh` (≈12 s), count of tables (28) | 1 |
| 2/5 | `20_tests.sql`: 36 PASS; `21_security_tests.sql`: 26 PASS | 2 |
| 3/5 | `demo_1_order_clerk.sql` as login `demo_order_clerk`: `place_order` succeeds, then refuses a 500-pide cart without changing anything; reading phone numbers and setting a status by hand are denied | 3, 5 |
| 4/5 | `demo_2_kitchen_clerk.sql` as login `demo_kitchen_clerk`: `complete_prep_batch` uses 7 components and adds 5 kg KOFTE-MIX; writing the stock ledger is denied | 3, 5 |
| 5/5 | `run_two_sessions.sh` G2.3: `deadlock detected` in part 1, no deadlock with `place_order` in part 2 | 4 |
| End | Pointer to `docs/REPORT.pdf` | — |

Parts 3 and 4 also stop after each block of output: a cart, the procedure call,
the denied action.

## Before recording

- Terminal font about 16–18 pt, window about 130 columns × 40 rows. Turn
  notifications off (Focus mode).
- Close every other psql session on `cmpe351_food`, otherwise `dropdb` fails.
- Rehearse once: `demo/run_demo.sh`, pressing Enter through it. The runner
  rebuilds the database at the start, so the recording can follow at once.

## Recording

1. **Cmd + Shift + 5**, then "Record Selected Portion" around the terminal window, then Record.
2. `cd ~/Desktop/cmpe351-project03 && demo/run_demo.sh`
3. At each `[Enter: next step]`, wait until the screen is read, then press Enter. Some guides:
   - title screens: about 5–8 s;
   - test lists: scroll a little if they run off the screen, about 10 s;
   - concurrency: wait until the run ends (about 20 s), then about 10 s on the result.
4. Stop the recording from the menu bar icon. The file goes to the Desktop.
5. Check that it is shorter than 8:00. Then upload it to YouTube as
   **Unlisted** (or to Google Drive with "anyone with the link").
6. Put the link in the classroom app, in `README.md` (section "Demo video") and
   on the title page of the report (`docs/report/report.html`). Then rebuild the
   PDF with `docs/report/build_report.sh`.

## If something goes wrong

- **`dropdb: ... is being accessed by other users`:** a psql session is still
  open on the database. Close it and start again.
- **A part shows other numbers than in the rehearsal:** this does not matter.
  The runner rebuilds at the start, so a new run always starts from the same data.
- **A mistake while recording:** stop, and start `demo/run_demo.sh` again. The
  database is rebuilt at the start of every run.

## Running one part alone

Each demo script also runs alone, without the waits:

```bash
psql -X -d cmpe351_food -U demo_order_clerk -f demo/demo_1_order_clerk.sql
```
```bash
psql -X -d cmpe351_food -U demo_kitchen_clerk -f demo/demo_2_kitchen_clerk.sql
```
```bash
concurrency/run_two_sessions.sh concurrency/g2_3_session_a.sql concurrency/g2_3_session_b.sql
```
