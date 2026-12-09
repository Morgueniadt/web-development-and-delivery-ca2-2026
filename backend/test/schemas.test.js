import test from "node:test";
import assert from "node:assert/strict";

import {
  changePasswordSchema,
  loginSchema,
  registerSchema,
  updateMeSchema,
} from "../src/schemas/auth.schemas.js";
import { updateFileSchema } from "../src/schemas/files.schemas.js";

test("registration accepts valid details and trims names", () => {
  const result = registerSchema.safeParse({
    first_name: " Ada ",
    last_name: " Lovelace ",
    email: "ada@example.com",
    password: "correct-horse",
  });

  assert.equal(result.success, true);
  assert.deepEqual(result.data, {
    first_name: "Ada",
    last_name: "Lovelace",
    email: "ada@example.com",
    password: "correct-horse",
  });
});

test("registration rejects invalid email and short password", () => {
  const result = registerSchema.safeParse({
    first_name: "Ada",
    last_name: "Lovelace",
    email: "not-an-email",
    password: "short",
  });

  assert.equal(result.success, false);
  assert.deepEqual(
    result.error.issues.map((issue) => issue.path[0]),
    ["email", "password"],
  );
});

test("login requires a valid email and a non-empty password", () => {
  assert.equal(
    loginSchema.safeParse({
      email: "ada@example.com",
      password: "secret",
    }).success,
    true,
  );
  assert.equal(
    loginSchema.safeParse({ email: "invalid", password: "" }).success,
    false,
  );
});

test("profile updates trim names and reject blank names", () => {
  const valid = updateMeSchema.safeParse({
    first_name: " Ada ",
    last_name: " Lovelace ",
  });

  assert.equal(valid.success, true);
  assert.deepEqual(valid.data, { first_name: "Ada", last_name: "Lovelace" });
  assert.equal(
    updateMeSchema.safeParse({ first_name: " ", last_name: "Lovelace" })
      .success,
    false,
  );
});

test("password changes require both passwords and enforce the new password minimum", () => {
  assert.equal(
    changePasswordSchema.safeParse({
      current_password: "current",
      new_password: "new-password",
    }).success,
    true,
  );
  assert.equal(
    changePasswordSchema.safeParse({
      current_password: "current",
      new_password: "short",
    }).success,
    false,
  );
});

test("file updates accept optional name and starred fields", () => {
  assert.equal(
    updateFileSchema.safeParse({ name: "  notes.txt ", is_starred: true })
      .success,
    true,
  );
  assert.equal(
    updateFileSchema.safeParse({ name: " ", is_starred: "yes" }).success,
    false,
  );
  assert.equal(updateFileSchema.safeParse({}).success, true);
});
