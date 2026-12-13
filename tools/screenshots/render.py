"""Render project screenshots into docs/screenshots.

  python render.py diagram     architecture diagram from diagram.html
  python render.py terminal    one PNG per file in captures/ (real command output)
  python render.py browser     API docs page and OpenSearch Dashboards (platform must be up
                               and scripts/dashboards.sh running)

Needs: pip install playwright. Uses the installed Microsoft Edge, so no browser download.
Account ID, IAM user name and public hostnames are masked in terminal renders.
"""
import html
import json
import os
import re
import subprocess
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
OUT = ROOT / "docs" / "screenshots"
OUT.mkdir(parents=True, exist_ok=True)

MASKS = [
    (re.compile(r"\b\d{12}\b"), "************"),  # any AWS account ID
    (re.compile(r"k8s-app-incident-[a-z0-9]+-[0-9]+\.ap-south-1\.elb\.amazonaws\.com"), "<alb-hostname>"),
    (re.compile(r"(:user/)[\w+=,.@-]+"), r"\1<iam-user>"),
    (re.compile(r"incident-desk-db\.[a-z0-9]+\.ap-south-1\.rds\.amazonaws\.com"), "<rds-endpoint>"),
    (re.compile(r"(Elastic IP: )[0-9.]+"), lambda m: m.group(1) + "x.x.x.x"),
    (re.compile(r"vpc-incident-desk-logs-[a-z0-9]+\.ap-south-1\.es\.amazonaws\.com"), "<opensearch-endpoint>"),
]

TITLES = {
    "01-cluster": "EKS cluster: nodes and pods",
    "02-workloads": "Helm releases and app workloads",
    "03-terraform": "Terraform: no drift",
    "04-api": "Incident Desk API",
    "05-opshost-security": "Ops host security posture",
    "06-automation": "Python automations",
    "07-opshost-ssm": "Ops host, configured by Ansible, reached over SSM",
    "08-hpa": "Autoscaling under load",
    "09-pod-kill": "Pod failure under traffic",
    "10-ansible": "Ansible playbook over SSM (rerun)",
    "11-debug-migration": "Debugging the failed migration Job",
    "12-up-finished": "scripts/up.sh finishing",
    "13-database-schema": "RDS PostgreSQL: schema created by the Alembic migration",
    "14-database-data": "RDS PostgreSQL: incident data and live connections",
    "15-database-rds": "RDS PostgreSQL: TLS connection and instance settings",
}

TERMINAL_CSS = """
body { margin: 0; background: #0b0f14; }
#win { display: inline-block; margin: 28px; border-radius: 10px; overflow: hidden;
       box-shadow: 0 12px 40px rgba(0,0,0,.55); background: #161b22; }
#bar { background: #21262d; padding: 10px 14px; font: 600 14px 'Segoe UI', sans-serif; color: #c9d1d9; }
#bar i { display: inline-block; width: 12px; height: 12px; border-radius: 50%; margin-right: 7px; }
#bar span { margin-left: 10px; }
pre { margin: 0; padding: 18px 22px 22px 22px; font: 17px/1.45 Consolas, 'Cascadia Mono', monospace;
      color: #c9d1d9; white-space: pre; }
.p { color: #7ee787; font-weight: 600; display: inline-block; max-width: 1500px; white-space: pre-wrap; word-break: break-word; vertical-align: top; }
.ok { color: #7ee787; }
.bad { color: #ff7b72; font-weight: 600; }
.hl { color: #e3b341; }
"""


def mask(text: str) -> str:
    for pattern, replacement in MASKS:
        text = pattern.sub(replacement, text)
    return text


def colourise(line: str) -> str:
    escaped = html.escape(line)
    if line.startswith("$ "):
        return f'<span class="p">{escaped}</span>'
    escaped = re.sub(r"\b(502|Error|ModuleNotFoundError[^<]*|STILL BILLING[^<]*|failed: 4/1)", r'<span class="bad">\1</span>', escaped)
    escaped = re.sub(r"\b(Running|Ready|deployed|Online|No changes\.|failed=0|Platform is up\.|OK:[^<]*)", r'<span class="ok">\1</span>', escaped)
    escaped = re.sub(r"(cpu: \d+%/70%|changed=\d+|unreachable=0)", r'<span class="hl">\1</span>', escaped)
    return escaped


def terminal_page(title: str, text: str) -> str:
    body = "\n".join(colourise(line) for line in mask(text).rstrip().splitlines())
    return (
        f"<html><head><meta charset='utf-8'><style>{TERMINAL_CSS}</style></head><body><div id='win'>"
        "<div id='bar'><i style='background:#ff5f56'></i><i style='background:#ffbd2e'></i>"
        f"<i style='background:#27c93f'></i><span>{html.escape(title)}</span></div>"
        f"<pre>{body}</pre></div></body></html>"
    )


def launch(playwright):
    return playwright.chromium.launch(channel="msedge", headless=True)


def render_terminal() -> None:
    with sync_playwright() as playwright:
        browser = launch(playwright)
        page = browser.new_page(viewport={"width": 2400, "height": 1400}, device_scale_factor=2)
        for capture in sorted((HERE / "captures").glob("*.txt")):
            title = TITLES.get(capture.stem, capture.stem)
            page.set_content(terminal_page(title, capture.read_text(encoding="utf-8", errors="replace")))
            box = page.locator("#win").bounding_box()
            clip = {"x": box["x"] - 28, "y": box["y"] - 28, "width": box["width"] + 56, "height": box["height"] + 56}
            target = OUT / f"{capture.stem}.png"
            page.screenshot(path=str(target), clip=clip)
            print("wrote", target.relative_to(ROOT))
        browser.close()


def render_diagram() -> None:
    with sync_playwright() as playwright:
        browser = launch(playwright)
        page = browser.new_page(viewport={"width": 1700, "height": 1090}, device_scale_factor=2)
        page.goto((HERE / "diagram.html").as_uri())
        page.wait_for_load_state("networkidle")
        target = OUT / "00-architecture.png"
        page.locator("#canvas").screenshot(path=str(target))
        print("wrote", target.relative_to(ROOT))
        browser.close()


def tf_output(name: str) -> str:
    return subprocess.run(
        ["terraform", f"-chdir={ROOT / 'terraform' / 'platform'}", "output", "-raw", name],
        capture_output=True, text=True, check=True,
    ).stdout.strip()


def render_browser() -> None:
    alb = subprocess.run(
        ["kubectl", "-n", "app", "get", "ingress", "incident-desk-api",
         "-o", "jsonpath={.status.loadBalancer.ingress[0].hostname}"],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    dashboards = os.getenv("DASHBOARDS_URL", "https://localhost:8443/_dashboards")
    headers = {"osd-xsrf": "true"}

    with sync_playwright() as playwright:
        browser = launch(playwright)

        # 1. Swagger UI served by the API itself. The page does not show the hostname.
        page = browser.new_page(viewport={"width": 1500, "height": 1000}, device_scale_factor=2)
        page.goto(f"http://{alb}/docs")
        page.wait_for_selector(".opblock")
        page.locator(".opblock-post").first.click()
        page.wait_for_timeout(800)
        page.screenshot(path=str(OUT / "20-api-docs.png"))
        print("wrote docs/screenshots/20-api-docs.png")
        page.close()

        # 2. OpenSearch Dashboards through the local tunnel.
        context = browser.new_context(
            ignore_https_errors=True, viewport={"width": 1800, "height": 1050}, device_scale_factor=2,
        )
        login = context.request.post(
            f"{dashboards}/auth/login", headers=headers,
            data={"username": tf_output("opensearch_username"), "password": tf_output("opensearch_password")},
        )
        if not login.ok:
            sys.exit(f"Dashboards login failed: {login.status}")

        # Select the global tenant so the tenant picker does not cover the page.
        context.request.post(
            f"{dashboards}/api/v1/multitenancy/tenant", headers=headers,
            data={"tenant": "", "username": tf_output("opensearch_username")},
        )

        # Index pattern as code: created through the saved objects API, safe to repeat.
        # The field list is what the UI's "refresh fields" button would fetch.
        meta = "&".join(f"meta_fields={name}" for name in ("_source", "_id", "_type", "_index", "_score"))
        fields = context.request.get(
            f"{dashboards}/api/index_patterns/_fields_for_wildcard?pattern=logs-*&{meta}", headers=headers,
        ).json()["fields"]
        context.request.post(
            f"{dashboards}/api/saved_objects/index-pattern/logs?overwrite=true", headers=headers,
            data={"attributes": {"title": "logs-*", "timeFieldName": "@timestamp", "fields": json.dumps(fields)}},
        )
        context.request.post(
            f"{dashboards}/api/opensearch-dashboards/settings", headers=headers,
            data={"changes": {"defaultIndex": "logs", "home:useNewHomePage": False}},
        )

        page = context.new_page()
        columns = "app.level,app.msg,app.method,app.path,app.status,app.duration_ms,kubernetes.pod_name"
        queries = {
            "21-dashboards-app-logs.png": "kubernetes.namespace_name:app and app.msg:*",
            "22-dashboards-errors.png": "app.msg:request and app.status >= 400",
        }
        for name, query in queries.items():
            url = (
                f"{dashboards}/app/data-explorer/discover#"
                f"?_a=(discover:(columns:!({columns}),sort:!()),metadata:(indexPattern:logs,view:discover))"
                f"&_g=(time:(from:now-4h,to:now))"
                f"&_q=(query:(language:kuery,query:'{query}'))"
            )
            for attempt in range(3):
                page.goto("about:blank")
                page.goto(url, timeout=120000)
                try:
                    # Either the results counter or the first-visit tenant picker shows up.
                    page.wait_for_selector(
                        '[data-test-subj="discoverQueryHits"], button:has-text("Confirm")', timeout=120000,
                    )
                except Exception:
                    continue
                confirm = page.get_by_role("button", name="Confirm")
                if confirm.count() and confirm.first.is_visible():
                    confirm.first.click()
                    page.wait_for_timeout(5000)
                    continue
                break
            page.wait_for_timeout(5000)
            page.screenshot(path=str(OUT / name))
            print("wrote docs/screenshots/" + name)
        browser.close()


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    {"terminal": render_terminal, "diagram": render_diagram, "browser": render_browser}.get(
        mode, lambda: sys.exit(__doc__)
    )()
