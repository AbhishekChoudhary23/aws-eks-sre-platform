# Open OpenSearch Dashboards on https://localhost:8443/_dashboards from PowerShell.
# Same behaviour as dashboards.sh: starts a TCP proxy pod, port-forwards to it,
# and removes the pod when you press Ctrl+C.
param([int]$Port = 8443)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$ns = "logging"
$pod = "os-proxy"

if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) {
    Write-Error "Port $Port is already in use. Close the other dashboards session or pass -Port 9443."
}

$endpoint = (terraform "-chdir=$root/terraform/platform" output -raw opensearch_endpoint).Trim()
if (-not $endpoint) { Write-Error "No OpenSearch endpoint in Terraform state. Is the platform up?" }

function Start-Proxy {
    kubectl -n $ns delete pod $pod --now --ignore-not-found 2>$null | Out-Null
    kubectl -n $ns run $pod --image=alpine/socat --restart=Never -- `
        tcp-listen:8443,fork,reuseaddr "tcp-connect:${endpoint}:443" | Out-Null
    kubectl -n $ns wait --for=condition=Ready "pod/$pod" --timeout=120s | Out-Null
}

try {
    Start-Proxy
    Write-Host ""
    Write-Host "Open:      https://localhost:$Port/_dashboards   (accept the certificate warning)"
    Write-Host "User:      admin"
    Write-Host "Password:  terraform -chdir=terraform/platform output -raw opensearch_password"
    Write-Host "Stop with Ctrl+C."
    Write-Host ""
    # kubectl port-forward exits with "lost connection to pod" now and then. Reconnect until Ctrl+C.
    while ($true) {
        kubectl -n $ns port-forward "pod/$pod" "${Port}:8443"
        Write-Host "Tunnel dropped; reconnecting..."
        Start-Sleep -Seconds 2
        $phase = kubectl -n $ns get pod $pod -o "jsonpath={.status.phase}" 2>$null
        if ($phase -ne "Running") { Start-Proxy }
    }
}
finally {
    kubectl -n $ns delete pod $pod --now --ignore-not-found 2>$null | Out-Null
}
