import { shutdownInstrumentation } from "./instrumentation.js";
import app from "./app.js";
import config from "./config.js";
import logger from "./logger.js";

const server = app.listen(config.PORT, () => {
  logger.info({ port: config.PORT }, "API listening");
});

for (const signal of ["SIGINT", "SIGTERM"]) {
  process.once(signal, () => {
    server.close(async (error) => {
      try {
        await shutdownInstrumentation();
        if (error) {
          logger.error({ err: error }, "API shutdown failed");
          process.exitCode = 1;
        }
      } catch (shutdownError) {
        logger.error({ err: shutdownError }, "Telemetry shutdown failed");
        process.exitCode = 1;
      }
    });
  });
}
