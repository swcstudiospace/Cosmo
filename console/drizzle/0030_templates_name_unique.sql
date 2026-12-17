-- Rename duplicate template names first (PR #135 review F-79): a
-- deployed database can already hold duplicates (from the pre-unique
-- seeding/save races), which would abort the index creation below.
-- The earliest row keeps the name; later duplicates gain their id as
-- a suffix, deterministically.
UPDATE `templates` SET `name` = `name` || ' (' || `id` || ')' WHERE `id` NOT IN (SELECT MIN(`id`) FROM `templates` GROUP BY `name`);
--> statement-breakpoint
CREATE UNIQUE INDEX `templates_name_unique` ON `templates` (`name`);
