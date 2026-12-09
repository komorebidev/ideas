"""Test Lab: build, start, stop and connect to the lab VM.

The lab (testlab-<suffix>) is deleted every night at 19:00 JST. This app lives in
vmpanel-<suffix>, which stays (no "lab" in its name), so it can show that the lab is gone and rebuild it:
"Build lab" runs the GitHub workflow testlab-build.yml (lab.bicep).

Settings come from App Service (bicep/flask.bicep). The VM username and password and
the GitHub token are Key Vault references, so the app reads them like any other setting.
Sign-in and the allow list live in auth.py.
"""
import ipaddress
import os
from datetime import datetime, timezone

import requests
from azure.identity import DefaultAzureCredential
from flask import Flask, jsonify, redirect, render_template, request, session, url_for

import auth

app = Flask(__name__)
app.register_blueprint(auth.bp)
app.before_request(auth.gate)

SUBSCRIPTION_ID = os.getenv("AZURE_SUBSCRIPTION_ID", "")
RESOURCE_GROUP = os.getenv("LAB_RESOURCE_GROUP", "")
VM_NAME = os.getenv("VM_NAME", "")
NSG_NAME = os.getenv("LAB_NSG_NAME", "")
GITHUB_REPOSITORY = os.getenv("GITHUB_REPOSITORY", "")
GITHUB_LAB_WORKFLOW = os.getenv("GITHUB_LAB_WORKFLOW", "testlab-build.yml")
NOT_SET = "Not configured"
CLEANUP_TIME = "19:00 JST"

ARM_BASE = "https://management.azure.com"
API_VERSION = "2024-07-01"
NETWORK_API_VERSION = "2024-03-01"
GITHUB_API = "https://api.github.com"

credential = DefaultAzureCredential()


def _setting(name):
    """A setting, or NOT_SET. A Key Vault reference App Service couldn't
    resolve (vault not ready, no permission) stays as '@Microsoft.KeyVault(...)'."""
    value = os.getenv(name, "").strip()
    if not value or value.startswith("@Microsoft.KeyVault("):
        return NOT_SET
    return value


# ---------------------------------------------------------------------------- Azure

class ArmError(RuntimeError):
    def __init__(self, status, text):
        super().__init__(f"Azure returned HTTP {status}: {text[:500]}")
        self.status = status


def vm_url(operation=None):
    url = (
        f"{ARM_BASE}/subscriptions/{SUBSCRIPTION_ID}"
        f"/resourceGroups/{RESOURCE_GROUP}"
        f"/providers/Microsoft.Compute/virtualMachines/{VM_NAME}"
    )
    if operation:
        url += f"/{operation}"
    return url


def arm_request(method, url, api_version=API_VERSION):
    token = credential.get_token("https://management.azure.com/.default").token
    response = requests.request(
        method,
        url,
        headers={"Authorization": f"Bearer {token}"},
        params={"api-version": api_version},
        timeout=30,
    )
    if not response.ok:
        raise ArmError(response.status_code, response.text)
    return response


def get_vm_status():
    response = arm_request("GET", vm_url("instanceView"))
    for item in response.json().get("statuses", []):
        code = item.get("code", "")
        if code.startswith("PowerState/"):
            return item.get("displayStatus", code)
    return "Status unavailable"


def get_vm_public_ip():
    try:
        vm_data = arm_request("GET", vm_url()).json()
        nic_refs = vm_data.get("properties", {}).get("networkProfile", {}).get("networkInterfaces", [])
        if not nic_refs:
            return "No NIC attached"

        nic_data = arm_request("GET", f"{ARM_BASE}{nic_refs[0]['id']}", api_version=NETWORK_API_VERSION).json()
        ip_configs = nic_data.get("properties", {}).get("ipConfigurations", [])
        if not ip_configs:
            return "No IP configurations"

        pub_ip_ref = ip_configs[0].get("properties", {}).get("publicIPAddress")
        if not pub_ip_ref:
            return "No Public IP assigned"

        pub_ip_data = arm_request("GET", f"{ARM_BASE}{pub_ip_ref['id']}", api_version=NETWORK_API_VERSION).json()
        return pub_ip_data.get("properties", {}).get("ipAddress", "IP unavailable")
    except Exception:
        app.logger.exception("Failed to fetch public IP")
        return "Unavailable"


def get_rdp_allowed_ip():
    """The IP the lab's Remote Desktop rule allows (network.bicep), or None."""
    if not NSG_NAME:
        return None
    try:
        nsg = arm_request(
            "GET",
            f"{ARM_BASE}/subscriptions/{SUBSCRIPTION_ID}/resourceGroups/{RESOURCE_GROUP}"
            f"/providers/Microsoft.Network/networkSecurityGroups/{NSG_NAME}",
            api_version=NETWORK_API_VERSION,
        ).json()
    except Exception:
        app.logger.exception("Failed to read the RDP rule")
        return None
    for rule in nsg.get("properties", {}).get("securityRules", []):
        if rule.get("name") == "allow-rdp-client-ip":
            prefix = rule.get("properties", {}).get("sourceAddressPrefix", "")
            return prefix.split("/")[0] or None
    return None


def perform_vm_action(action):
    operations = {"start": "start", "stop": "deallocate"}
    operation = operations.get(action)
    if not operation:
        raise ValueError("Unsupported action.")
    arm_request("POST", vm_url(operation))
    if action == "stop":
        return "Stop request accepted. Azure is deallocating."
    return "Start request accepted. Azure is starting."


# --------------------------------------------------------------------------- GitHub

def _github_headers():
    return {
        "Authorization": f"Bearer {_setting('GITHUB_TOKEN')}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }


def github_ready():
    return bool(GITHUB_REPOSITORY and _setting("GITHUB_TOKEN") != NOT_SET)


def _ago(iso):
    try:
        then = datetime.fromisoformat(iso.replace("Z", "+00:00"))
    except (AttributeError, ValueError):
        return ""
    minutes = int((datetime.now(timezone.utc) - then).total_seconds() // 60)
    if minutes < 1:
        return "just now"
    if minutes < 60:
        return f"{minutes} min ago"
    hours = minutes // 60
    return f"{hours} h ago" if hours < 24 else f"{hours // 24} d ago"


def latest_build():
    """The newest run of the build workflow as a small dict, or None."""
    if not github_ready():
        return None
    try:
        response = requests.get(
            f"{GITHUB_API}/repos/{GITHUB_REPOSITORY}/actions/workflows/{GITHUB_LAB_WORKFLOW}/runs",
            headers=_github_headers(),
            params={"per_page": 1},
            timeout=15,
        )
        response.raise_for_status()
        runs = response.json().get("workflow_runs", [])
    except Exception:
        app.logger.exception("Could not read the build workflow")
        return None
    if not runs:
        return None
    run = runs[0]
    status = run.get("status", "")
    started = run.get("run_started_at") or run.get("created_at") or ""
    return {
        "active": status in ("queued", "in_progress", "waiting", "requested", "pending"),
        "status": status,
        "conclusion": run.get("conclusion") or "",
        "started_ago": _ago(started),
        "started_at": started,
        "finished_ago": _ago(run.get("updated_at") or ""),
        "url": run.get("html_url", ""),
    }


def start_build(client_ip):
    response = requests.post(
        f"{GITHUB_API}/repos/{GITHUB_REPOSITORY}/actions/workflows/{GITHUB_LAB_WORKFLOW}/dispatches",
        headers=_github_headers(),
        json={"ref": "main", "inputs": {"client_ip": client_ip}},
        timeout=15,
    )
    if response.status_code not in (200, 204):
        raise RuntimeError(f"GitHub returned HTTP {response.status_code}: {response.text[:300]}")


def visitor_ipv4():
    """The visitor's public IPv4 address as App Service saw it, or None."""
    candidates = [
        request.headers.get("X-Client-IP", ""),
        request.headers.get("X-Forwarded-For", "").split(",")[0],
        request.remote_addr or "",
    ]
    for raw in candidates:
        raw = raw.strip()
        if raw.count(":") == 1:  # "1.2.3.4:5678"
            raw = raw.split(":")[0]
        try:
            ip = ipaddress.ip_address(raw)
        except ValueError:
            continue
        if ip.version == 4 and ip.is_global:
            return str(ip)
    return None


# ---------------------------------------------------------------------------- Pages

@app.route("/", methods=["GET", "POST"])
def index():
    if request.method == "POST":
        action = request.form.get("action", "")
        try:
            if action == "build":
                ip = visitor_ipv4()
                if not github_ready():
                    raise RuntimeError("The Build lab button isn't set up: run bicep/setup-testlab.ps1 with -GitHubToken.")
                if not ip:
                    raise RuntimeError("Couldn't find your public IPv4 address. Run the build from GitHub Actions and type it there.")
                build = latest_build()
                if build and build["active"]:
                    session["message"] = "A build is already running."
                else:
                    start_build(ip)
                    session["message"] = f"Build started. Remote Desktop will be allowed from {ip}."
                    session["build_requested_at"] = datetime.now(timezone.utc).isoformat()
            else:
                session["message"] = perform_vm_action(action)
        except Exception as exc:
            app.logger.exception("Action failed")
            session["error"] = str(exc)
        # Post/Redirect/Get: a refresh never repeats the action.
        return redirect(url_for("index"))

    message = session.pop("message", None)
    error = session.pop("error", None)

    lab = "ready"
    status = "Unable to retrieve status"
    public_ip = "Unavailable"
    rdp_ip = None
    try:
        status = get_vm_status()
        public_ip = get_vm_public_ip()
        rdp_ip = get_rdp_allowed_ip()
    except ArmError as exc:
        if exc.status == 404:
            lab = "missing"
            status = "Lab not built"
        else:
            app.logger.exception("Could not retrieve details")
            lab = "unknown"
            if not error:
                error = "Could not read the lab from Azure. Check the web app's permissions."
    except Exception:
        app.logger.exception("Could not retrieve details")
        lab = "unknown"
        if not error:
            error = "Could not reach Azure. Try again in a minute."

    build = latest_build()
    requested_at = _recent_request()
    if (build and build["active"]) or requested_at:
        lab_state = "building"
    else:
        lab_state = lab
    # When the build started (for the elapsed timer): GitHub's start time, or the
    # button press if GitHub hasn't listed the run yet.
    build_started_at = (build["started_at"] if build and build["active"] else "") or requested_at or ""
    build_failed = bool(
        build and not build["active"] and build["conclusion"] not in ("", "success") and lab != "ready"
    )

    status_lower = status.lower()
    vm_busy = any(word in status_lower for word in ("starting", "stopping", "deallocating"))

    return render_template(
        "index.html",
        vm_name=VM_NAME,
        vm_status="Building" if lab_state == "building" and lab != "ready" else status,
        vm_ip=public_ip,
        vm_username=_setting("VM_ADMIN_USERNAME"),
        vm_password=_setting("VM_ADMIN_PASSWORD"),
        user_email=(auth.current_user() or {}).get("email", ""),
        lab_state=lab_state,
        lab_exists=(lab == "ready"),
        build=build,
        build_failed=build_failed,
        github_ready=github_ready(),
        my_ip=visitor_ipv4(),
        rdp_ip=rdp_ip,
        cleanup_time=CLEANUP_TIME,
        build_started_at=build_started_at,
        auto_refresh=(vm_busy and lab_state != "building"),
        message=message,
        error=error,
    )


def _recent_request():
    """The time 'Build lab' was pressed, if within the last 90 seconds (GitHub can take
    a few seconds to list a new run, so the page keeps showing 'Building' meanwhile)."""
    value = session.get("build_requested_at", "")
    try:
        when = datetime.fromisoformat(value)
    except (TypeError, ValueError):
        return ""
    if (datetime.now(timezone.utc) - when).total_seconds() > 90:
        session.pop("build_requested_at", None)
        return ""
    return value


@app.route("/api/lab-state")
def api_lab_state():
    """Polled by the Building card: is a build still running? (No reload while it is.)"""
    build = latest_build()
    return jsonify({"building": bool((build and build["active"]) or _recent_request())})


@app.route("/api/health")
def api_health():
    """Setup check (no values, only whether things are in place)."""
    return jsonify({
        "sign_in": auth.sign_in_on(),
        "allowed_emails": len(auth.ALLOWED_EMAILS),
        "vm_configured": bool(SUBSCRIPTION_ID and RESOURCE_GROUP and VM_NAME),
        "vm_username_from_key_vault": _setting("VM_ADMIN_USERNAME") != NOT_SET,
        "vm_password_from_key_vault": _setting("VM_ADMIN_PASSWORD") != NOT_SET,
        "build_button": github_ready(),
    })


# Sessions only carry one-off messages between a button press and the next page.
# The key is made fresh at each start; a restart just drops an unread message.
app.secret_key = os.urandom(32)

if __name__ == "__main__":
    app.run(debug=True)
