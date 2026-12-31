# Football Squares

A 100-square football board for parties. Friends join from their phones, the TV shows the board, and winners come from live NFL scores.

- `index.html`: the phone page, which also has hosting and admin tools
- `tv/index.html`: the TV page. It's written in older JavaScript so smart TV browsers can run it.
- Payment links: the `PAY` line in `index.html`
- `common.js`: shared code, the icon list and the player colors
- `supabase/migrations/`: the database. All the rules (dealing squares, drawing numbers, scoring, payouts) live here.
- `tools/`: `npm test` plays whole games against a local Postgres, and `npm run dev` previews the site with a pretend game. Set `PGURL` first (see `tools/db.mjs`).

## Rules

- Squares are dealt at random. Numbers are drawn when an admin locks the board.
- Payouts are 20/20/20/40 by default. The final payout uses the final score, including overtime.
- If an unsold square wins a quarter, its money rolls to the next one. If it wins the final, the money goes to the most recent quarter winner.

Scores come from ESPN's unofficial public feed, which can change without notice. Admins can type scores in by hand.

It shares a Supabase project with Football Bingo but keeps its tables in a separate `squares` schema. The admins' names are in `squares.config` under `admins`. They can start games and are admins of any game they join; `004_admins_by_name.sql` explains the safeguards.

Players choose their name from Football Bingo's list, read live from its `people` table. Anyone not on it can type a name, which is saved in `squares.people` for next time. Choosing the name of someone already playing signs in as them, except for admins, who use "Use another phone".

Icons are from Microsoft's Fluent Emoji (MIT license), plus a few drawn for this game. Fonts are Barlow Condensed and Alfa Slab One (SIL Open Font License).
