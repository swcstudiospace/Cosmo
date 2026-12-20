-- Rename duplicate template names first (PR #135 review F-79): a
-- deployed database can already hold duplicates (from the pre-unique
-- seeding/save races), which would abort the index creation below.
-- The earliest row keeps the name; later duplicates gain a suffix of
-- their id plus 48 random bits (PR #135 review F-92), so the rewrite
-- itself cannot collide with an existing name.
UPDATE `templates` SET `name` = `name` || ' (duplicate ' || `id` || '-' || lower(hex(randomblob(6))) || ')' WHERE `id` NOT IN (SELECT MIN(`id`) FROM `templates` GROUP BY `name`);
--> statement-breakpoint
CREATE UNIQUE INDEX `templates_name_unique` ON `templates` (`name`);
