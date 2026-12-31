ALTER TABLE thread_entries ADD COLUMN call_summary TEXT;
--> statement-breakpoint
ALTER TABLE thread_entries ADD COLUMN started_at INTEGER;
--> statement-breakpoint
ALTER TABLE thread_entries ADD COLUMN completed_at INTEGER;
--> statement-breakpoint
ALTER TABLE thread_entries ADD COLUMN duration_ms INTEGER;
--> statement-breakpoint
ALTER TABLE thread_entries ADD COLUMN heartbeat_at INTEGER;
--> statement-breakpoint
UPDATE thread_entries SET started_at = created_at, heartbeat_at = created_at WHERE kind = 'tool_call';
--> statement-breakpoint
UPDATE thread_entries SET completed_at = created_at, duration_ms = 0 WHERE kind = 'tool_call' AND tool_status IS NOT NULL AND tool_status != 'running';
