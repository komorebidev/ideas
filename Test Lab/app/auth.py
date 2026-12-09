"""Sign-in for Test Lab: email code (Entra External ID) + an allow list.

Who you are comes from App Service's built-in sign-in ("Easy Auth"), which puts
the signed-in person's claims in the X-MS-CLIENT-PRINCIPAL header. App Service
removes that header from incoming requests, so the browser can never fake it,
but only while App Service sign-in is on (WEBSITE_AUTH_ENABLED=true). With
sign-in off, nobody counts as signed in and every page stays locked.

Unlike Tango there is no open sign-up: only the emails in ALLOWED_EMAILS get in.
An empty list lets nobody in. Everyone else sees /not-invited.
"""
import base64
import json
import os
import re
from urllib.parse import quote, urlparse

from flask import Blueprint, g, jsonify, redirect, render_template, request

ALLOWED_EMAILS = {
    email.strip().lower()
    for email in re.split(r"[,;\s]+", os.getenv("ALLOWED_EMAILS", ""))
    if email.strip()
}
# Local development only: pretend this email is signed in (never set on Azure).
DEV_USER_EMAIL = os.getenv("DEV_USER_EMAIL", "").strip().lower()

PUBLIC_PREFIXES = ("/static/", "/login", "/not-invited", "/logout", "/api/health")

bp = Blueprint("auth", __name__)


def sign_in_on():
    return os.getenv("WEBSITE_AUTH_ENABLED", "").strip().lower() == "true"


def _decode_principal(header_value):
    try:
        padded = header_value + "=" * (-len(header_value) % 4)
        data = json.loads(base64.b64decode(padded).decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return {}
    claims = {}
    for claim in data.get("claims") or []:
        typ, val = claim.get("typ"), claim.get("val")
        if typ and val is not None:
            claims.setdefault(typ, val)
    return claims


def current_user():
    """The signed-in person as {"email"}, or None."""
    if "lab_user" in g:
        return g.lab_user
    user = None
    if sign_in_on():
        claims = _decode_principal(request.headers.get("X-MS-CLIENT-PRINCIPAL", ""))
        user_id = (
            claims.get("http://schemas.microsoft.com/identity/claims/objectidentifier")
            or claims.get("oid")
            or request.headers.get("X-MS-CLIENT-PRINCIPAL-ID", "")
        )
        email = (
            claims.get("emails")
            or claims.get("email")
            or claims.get("http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress")
            or claims.get("preferred_username")
            or request.headers.get("X-MS-CLIENT-PRINCIPAL-NAME", "")
        )
        if user_id:
            user = {"email": str(email or "").strip().lower()}
    elif DEV_USER_EMAIL:
        user = {"email": DEV_USER_EMAIL}
    g.lab_user = user
    return user


def is_allowed(user):
    return bool(user and user["email"] and user["email"] in ALLOWED_EMAILS)


def _same_origin():
    """Block start/stop requests sent from another website (CSRF)."""
    origin = request.headers.get("Origin") or request.headers.get("Referer")
    if not origin:
        return True
    return urlparse(origin).netloc == request.host


def gate():
    """before_request: every page except sign-in pages needs an allowed account."""
    path = request.path
    if path.startswith(PUBLIC_PREFIXES):
        return None
    user = current_user()
    if user is None:
        if request.method == "GET":
            return redirect("/login?next=" + quote(request.full_path.rstrip("?"), safe="/?=&"))
        return jsonify({"error": "Sign in first."}), 401
    if not is_allowed(user):
        if request.method == "GET":
            return redirect("/not-invited")
        return jsonify({"error": "This account is not allowed."}), 403
    if request.method not in ("GET", "HEAD", "OPTIONS") and not _same_origin():
        return jsonify({"error": "Request came from another site."}), 403
    return None


def _safe_next(value):
    value = str(value or "/")
    return value if value.startswith("/") and not value.startswith("//") else "/"


@bp.route("/login")
def login_page():
    user = current_user()
    next_path = _safe_next(request.args.get("next"))
    if is_allowed(user):
        return redirect(next_path)
    return render_template(
        "login.html",
        sign_in=sign_in_on(),
        login_url="/.auth/login/aad?post_login_redirect_uri=" + quote(next_path, safe=""),
    )


@bp.route("/not-invited")
def not_invited_page():
    user = current_user()
    if is_allowed(user):
        return redirect("/")
    return render_template("not_invited.html", email=(user or {}).get("email", ""))


@bp.route("/logout")
def logout():
    if not sign_in_on():
        return redirect("/login")
    return redirect("/.auth/logout?post_logout_redirect_uri=/login")


@bp.route("/api/health/whoami")
def api_health_whoami():
    """Setup check: what sign-in tells Test Lab about you (claim names, not values)."""
    if not sign_in_on():
        return jsonify({"sign_in": False})
    claims = _decode_principal(request.headers.get("X-MS-CLIENT-PRINCIPAL", ""))
    user = current_user()
    return jsonify({
        "sign_in": True,
        "signed_in": user is not None,
        "email": (user or {}).get("email", ""),
        "allowed": is_allowed(user),
        "claim_types": sorted(claims.keys()),
    })
