ALTER TABLE thread_entries ADD COLUMN prev_hash TEXT;
--> statement-breakpoint
ALTER TABLE thread_entries ADD COLUMN entry_hash TEXT;
--> statement-breakpoint
ALTER TABLE tasks ADD COLUMN chain_head_hash TEXT;
--> statement-breakpoint
ALTER TABLE tasks ADD COLUMN chain_head_entry_id INTEGER;
--> statement-breakpoint
ALTER TABLE tasks ADD COLUMN chain_genesis_entry_id INTEGER;
--> statement-breakpoint
ALTER TABLE tasks ADD COLUMN chain_checkpoint TEXT;
