import http from "k6/http";
import { check } from "k6";

const baseUrl = (__ENV.BASE_URL || "http://localhost:3000").replace(/\/+$/, "");

export const options = {
  stages: [
    { duration: "30s", target: 10 },
    { duration: "1m", target: 50 },
    { duration: "30s", target: 0 },
  ],
  thresholds: {
    checks: ["rate>0.99"],
    http_req_duration: ["p(95)<1000"],
    http_req_failed: ["rate<0.01"],
  },
};

export default function () {
  const response = http.get(`${baseUrl}/health`, {
    tags: { endpoint: "health" },
  });

  check(response, {
    "health endpoint returns 200": (res) => res.status === 200,
    "health endpoint returns healthy status": (res) =>
      res.json("status") === "ok",
  });
}
