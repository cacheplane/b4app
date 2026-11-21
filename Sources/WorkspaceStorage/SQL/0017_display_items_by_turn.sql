-- Open work is recounted from one turn's agent items on every tool event, so the items are found by turn.
CREATE INDEX "displayItemsByTurn" ON "displayItems" ("turnId");
