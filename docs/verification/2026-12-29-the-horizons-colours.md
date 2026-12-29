## 2026-12-29: The horizon's colours

Decision D-413, design `docs/superpowers/specs/2026-12-29-horizon-sky-design.md`.

- **Tests:** `HorizonSkyTests` holds the sunrise and sunset of Los Angeles, London, Sydney and Tokyo to published times within 4 minutes, asked at three hours of the day; each time of day's colours; the bright spot's place; that no minute of a day jumps in six places and seasons, short days, short nights and midnight included; a polar day and night; and that every time zone the system lists has a city. `NewThreadHorizonTests` holds the drawn line's brightest point and colour at sunrise, midday, sunset and night. Each was seen failing first, but for the test that nothing jumps, which a placeholder with no changes passed.
- **Seen, Mac, drawn off screen:** eight times of one day at 1000 by 700.
- **Seen, iPad Pro 11-inch Simulator, over the keyboard:** midday in Los Angeles, and at the same moment dusk in Newfoundland, by launching with that time zone.
- **Not checked:** the shipped app by hand, the colours changing over an evening left open, and processor use (it is drawn once a minute).
