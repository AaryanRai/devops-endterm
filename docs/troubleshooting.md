# Troubleshooting Write-up

Method used for every incident: **observe the symptom → test layer by layer (client → Nginx →
upstream → process → logs) → identify the root cause → apply the smallest fix → verify every
layer → document.** All exercises ran on the disposable lab VM via
`sudo ./scripts/troubleshoot_lab.sh`, which records each command with its real output in
[`docs/evidence/troubleshooting-lab.txt`](evidence/troubleshooting-lab.txt) and restores
everything through a trap even if interrupted. SSH and the firewall's SSH rule are never touched.

> STATUS: PREPARED. The sections below are filled from the real lab output after the lab is run.

## Exercise 1: Application service stopped (upstream failure)

**Break:** `sudo systemctl stop devops-webapp`

**Symptom:** _(placeholder: real output to be inserted from troubleshooting-lab.txt)_

**Diagnosis:** _(placeholder)_

**Root cause:** _(placeholder)_

**Fix and verification:** _(placeholder)_

## Exercise 2: Invalid Nginx configuration

**Break:** _(placeholder)_

**Symptom / diagnosis:** _(placeholder)_

**Root cause / fix / verification:** _(placeholder)_

## Lessons learned

_(placeholder)_
