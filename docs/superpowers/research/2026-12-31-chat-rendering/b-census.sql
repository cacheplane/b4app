SELECT 'threads' AS what, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(i.n,0)) AS items,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(t.n,0)) AS turns,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(i.bytes,0)) AS bytes
FROM "threads" h
LEFT JOIN (SELECT "threadId", count(*) n, sum(octet_length("payload"::text)) bytes FROM "displayItems" GROUP BY 1) i ON i."threadId" = h."id"
LEFT JOIN (SELECT "threadId", count(*) n FROM "turns" GROUP BY 1) t ON t."threadId" = h."id"
WHERE h."userDeletedAt" IS NULL;

SELECT CASE WHEN "role"='user' THEN 'user' WHEN "role"='system' THEN 'system' WHEN "role"='tool' THEN 'tool'
            WHEN "type"='agentMessage' THEN 'reply' ELSE 'thought' END AS kind, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(char_length("payload"->>'text'),0)) AS text,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(char_length(coalesce("payload"->>'aggregatedOutput',"payload"->>'output')),0)) AS output,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY octet_length("payload"::text)) AS bytes
FROM "displayItems" GROUP BY 1 ORDER BY 1;

SELECT 'turns' AS what, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY c.tools) AS tools,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY c.items) AS items
FROM (SELECT t."id", count(d."id") AS items, count(d."id") FILTER (WHERE d."role"='tool') AS tools
      FROM "turns" t LEFT JOIN "displayItems" d ON d."turnId" = t."id" GROUP BY t."id") c;

WITH r AS (SELECT "id", replace("payload"->>'text', E'\r', '') AS t FROM "displayItems"
           WHERE "role"='assistant' AND "type"='agentMessage'),
blocks AS (SELECT r."id", max(char_length(b)) AS longest FROM r, regexp_split_to_table(r.t, E'\n[ \t]*\n') b GROUP BY 1),
lines AS (SELECT r."id", max(char_length(l)) AS longest, count(*) FILTER (WHERE l ~ E'^[ \t]*[|]') AS pipes,
                 count(*) FILTER (WHERE l ~ E'^[ \t]*```') AS fences FROM r, regexp_split_to_table(r.t, E'\n') l GROUP BY 1)
SELECT 'replies' AS what, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY blocks.longest) AS longest_block,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY lines.longest) AS longest_line,
  count(*) FILTER (WHERE lines.pipes > 1) AS with_table, max(lines.pipes) AS most_table_lines,
  count(*) FILTER (WHERE lines.fences > 0) AS with_fence
FROM blocks JOIN lines USING ("id");
