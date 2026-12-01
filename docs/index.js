// Sign in, create an account, or name the company of an account that doesn't have one yet.
import { api, busy, db, say, showLoadError, signOut, UNREACHABLE } from "./app.js";

const steps = { loading: "", "sign-in": "Sign in", create: "Create account", "name-company": "Name your company" };

// Shows one step and puts the cursor in its first field.
function show(step) {
  for (const id of Object.keys(steps)) document.getElementById(id).hidden = id !== step;
  document.title = `${steps[step]} · Link Check`;
  document.querySelector(`#${step} input`)?.focus();
}

// Signed out, the address picks the form, so "Create an account" and Back work like links.
function showForms() {
  show(location.hash === "#create" ? "create" : "sign-in");
}

function value(id) {
  return document.getElementById(id).value.trim();
}

// Signed in: on to the checks, or the "Name your company" step for an account without a company.
async function enter(user) {
  const { data, error } = await db.from("organizations").select("id").maybeSingle();
  if (error) throw error;
  if (data) return location.replace("checks.html");
  askForName(user);
}

function askForName(user, name = "", problem = "") {
  document.getElementById("signed-in-as").textContent = user.email;
  document.getElementById("company-name").value = name;
  show("name-company");
  if (problem) say(document.querySelector("#company-form .message"), "error", problem);
}

// Creates the company and opens its checks. If that fails, the account stays signed in on the
// "Name your company" step, so trying again only takes the name.
async function createCompany(user, name) {
  let problem;
  try {
    const { status, body } = await api("POST", "/admin/organization", { name });
    if (status === 200 || status === 201) return location.replace("checks.html");
    problem = body.messages?.join(" ") || "Couldn't create your company. Try again.";
  } catch {
    problem = UNREACHABLE;
  }
  askForName(user, name, problem);
}

// Supabase's own messages are plain ("Password should be at least 8 characters."), except these.
function authProblem(error) {
  if (error.name === "AuthRetryableFetchError") return UNREACHABLE;
  if (error.code === "invalid_credentials") return "Wrong email or password.";
  if (error.code === "user_already_exists" || error.code === "email_exists") return "This email already has an account. Sign in instead.";
  if (error.code?.startsWith("over_")) return "Too many attempts. Wait a minute, then try again.";
  return error.message;
}

// Runs a form's handler with its button busy. The handler returns a problem to show, or nothing.
function onSubmit(id, working, handler) {
  const form = document.getElementById(id);
  const button = form.querySelector("button[type=submit]");
  const message = form.querySelector(".message");
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    message.hidden = true;
    const done = busy(button, working);
    const problem = await handler().catch(() => UNREACHABLE);
    done();
    if (problem) say(message, "error", problem);
  });
}

onSubmit("sign-in-form", "Signing in…", async () => {
  const { data, error } = await db.auth.signInWithPassword({
    email: value("sign-in-email"),
    password: document.getElementById("sign-in-password").value,
  });
  if (error) return authProblem(error);
  await enter(data.user);
});

onSubmit("create-form", "Creating account…", async () => {
  const { data, error } = await db.auth.signUp({
    email: value("create-email"),
    password: document.getElementById("create-password").value,
  });
  if (error) return authProblem(error);
  if (!data.session) return "Check your email to confirm your address, then sign in.";
  await createCompany(data.user, value("create-company"));
});

onSubmit("company-form", "Creating…", async () => {
  const { data } = await db.auth.getSession();
  if (!data.session) return showForms();
  await createCompany(data.session.user, value("company-name"));
});

document.getElementById("switch-account").addEventListener("click", signOut);

addEventListener("hashchange", () => {
  if (!document.getElementById("sign-in").hidden || !document.getElementById("create").hidden) showForms();
});

const { data } = await db.auth.getSession();
if (data.session) {
  enter(data.session.user).catch(() => showLoadError(document.getElementById("content"), UNREACHABLE));
} else {
  showForms();
}
