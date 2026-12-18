import { migrate } from "drizzle-orm/mysql2/migrator";
import { db, pool } from "../src/db.js";
import config from "../src/config.js";
import logger from "../src/logger.js";

// Run with: npm run db:migrate
// Runs the migrations in db/migrations that haven't run on this database yet, in order.

logger.info({ database: config.DB_NAME }, "Running database migrations");
await migrate(db, { migrationsFolder: "db/migrations" });
logger.info({ database: config.DB_NAME }, "Database migrations complete");

await pool.end();
