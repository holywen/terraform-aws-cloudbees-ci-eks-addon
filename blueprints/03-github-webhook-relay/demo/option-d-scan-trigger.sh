#!/usr/bin/env bash
# Option D helper: enable/disable the periodic scan ("Periodically if not otherwise run") on the github-demo multibranch job.
# Why a script: PeriodicFolderTrigger has no CasC symbol in this CBCI version (a CasC `triggers:` entry crash-loops the controller),
# so the trigger is written into the job's config.xml on the controller PVC and the controller is restarted to load it.
# Usage: option-d-scan-trigger.sh on [interval_minutes]   |   option-d-scan-trigger.sh off
set -euo pipefail
NS=${NS:-cbci}; POD=${POD:-hkjc-demo-0}; F=/var/jenkins_home/jobs/github-demo/config.xml
T=com.cloudbees.hudson.plugins.folder.computed.PeriodicFolderTrigger
case "${1:-}" in
  on)  MS=$(( ${2:-2} * 60000 ))
       kubectl -n "$NS" exec "$POD" -- sh -c "cp $F /var/jenkins_home/github-demo.config.xml.bak &&
         sed -i 's#<triggers/>#<triggers><$T><spec>* * * * *</spec><interval>$MS</interval></$T></triggers>#' $F && grep -c PeriodicFolderTrigger $F" ;;
  off) kubectl -n "$NS" exec "$POD" -- sh -c "cp $F /var/jenkins_home/github-demo.config.xml.bak &&
         sed -i -e '/<triggers>/,/<\/triggers>/c\\  <triggers/>' $F && grep -c '<triggers/>' $F" ;;
  *) echo "usage: $0 on [minutes] | off" >&2; exit 2 ;;
esac
kubectl -n "$NS" delete pod "$POD" --wait=false
echo "controller restarting; wait for: kubectl -n $NS get pod $POD"
