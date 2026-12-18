// All of the environment variables used by the app.

const config = {
  NODE_ENV: process.env.NODE_ENV || "development",
  PORT: Number(process.env.PORT) || 3000,
  LOG_LEVEL: process.env.LOG_LEVEL || "info",
  LOKI_URL: process.env.LOKI_URL,
  LOKI_USERNAME: process.env.LOKI_USERNAME,
  LOKI_PASSWORD: process.env.LOKI_PASSWORD,
  LOKI_TENANT_ID: process.env.LOKI_TENANT_ID,

  DB_HOST: process.env.DB_HOST,
  DB_PORT: Number(process.env.DB_PORT) || 3306,
  DB_USER: process.env.DB_USER,
  DB_PASSWORD: process.env.DB_PASSWORD,
  DB_NAME: process.env.DB_NAME,

  // Signs login tokens and local storage links. Must be long and random in production.
  APP_SECRET: process.env.APP_SECRET,

  // The API's own public URL. Used to build links to files with the local driver.
  API_URL: process.env.API_URL || "http://localhost:3000",

  // The frontend's URL. Only this origin may call the API from a browser.
  CORS_ORIGIN: process.env.CORS_ORIGIN || "http://localhost:5173",

  MAX_UPLOAD_MB: Number(process.env.MAX_UPLOAD_MB) || 50,

  // Authentication endpoint rate limits. Each auth task has its own process-local store.
  AUTH_RATE_LIMIT_WINDOW_MS:
    Number(process.env.AUTH_RATE_LIMIT_WINDOW_MS) || 15 * 60 * 1000,
  AUTH_LOGIN_RATE_LIMIT: Number(process.env.AUTH_LOGIN_RATE_LIMIT) || 10,
  AUTH_REGISTER_RATE_LIMIT: Number(process.env.AUTH_REGISTER_RATE_LIMIT) || 5,
  AUTH_PASSWORD_CHANGE_RATE_LIMIT:
    Number(process.env.AUTH_PASSWORD_CHANGE_RATE_LIMIT) || 5,
  REGISTER_RATE_LIMIT_WINDOW_MS:
    Number(process.env.REGISTER_RATE_LIMIT_WINDOW_MS) || 60 * 60 * 1000,

  // "local" or "s3"
  STORAGE_DRIVER: process.env.STORAGE_DRIVER || "local",
  UPLOAD_DIR: process.env.UPLOAD_DIR || "./uploads",
  S3_BUCKET: process.env.S3_BUCKET,
  AWS_REGION: process.env.AWS_REGION,
};

export default config;
