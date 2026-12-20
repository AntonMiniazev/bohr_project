# Ampere host schedule

These files mirror the automation verified on `oppie-server`. The host uses UTC. At 04:00 the wake timer requests startup. At 05:30 the stop timer requests suspend. An earlier manual wake runs startup through the resume hook.

Both the timer and `sudo systemctl suspend` use the same preparation unit. It confirms Kafka Connect has stopped the Debezium connector, then shuts down node4, node3, node2, node1, and the control plane through the QEMU guest agent. A failed preparation blocks suspend. Startup waits for Kubernetes and CDC dependencies before starting the connector. The ready file records startup success. Airflow does not currently use it as a scheduling gate. The preparation drop-in applies to suspend only.

## Install on the Ubuntu KVM host

Run from `ops/host-schedule` in the checkout on `oppie-server`, in Bash. Review the deployed files before replacing them. The host needs libvirt, Bash, OpenSSH, `jq`, `timeout`, `flock`, and `nc`. Verify that the `oppie` account can reach the control plane as `ampere` and run `kubectl`. The mirrored scripts inherit the host's SSH settings that skip SSH host key verification.

```bash
sudo install -m 0755 ampere-window-start.sh ampere-window-stop.sh /usr/local/sbin/
sudo install -m 0755 ampere-window-resume /usr/lib/systemd/system-sleep/
sudo install -m 0644 ampere-window-start.{service,timer} ampere-window-stop.{service,timer} \
  ampere-suspend-prepare.service /etc/systemd/system/
sudo install -D -m 0644 systemd-suspend.service.d/ampere.conf \
  /etc/systemd/system/systemd-suspend.service.d/ampere.conf
sudo systemctl daemon-reload
sudo systemd-analyze verify ampere-window-start.service ampere-window-stop.service \
  ampere-suspend-prepare.service ampere-window-start.timer ampere-window-stop.timer
sudo systemctl enable --now ampere-window-start.timer ampere-window-stop.timer
```

## Guest agent channel on newly provisioned VMs

The pinned libvirt 0.9.0 provider supports ACPI but its domain schema has no channel or controller attributes. For each newly provisioned VM, use `virsh -c qemu:///system edit VM_NAME` during a planned power-off to add the following only if each element is missing. A cold start activates the persistent XML.

```xml
<controller type='virtio-serial' index='0'/>
<channel type='unix'>
  <target type='virtio' name='org.qemu.guest_agent.0'/>
</channel>
```

Place both entries inside `<devices>`. If a virtio-serial controller already exists, keep it and add only the missing channel. Existing five Bohr VMs already have the channel. Guest agent activation is device-triggered.

## Verify a normal cycle

On `oppie-server`, inspect the timers and their journal after a cycle. A scheduled start proves RTC wake only if the host entered suspend beforehand and the kernel recorded resume around the timer deadline.

```bash
systemctl list-timers --all 'ampere-*'
journalctl -u ampere-window-start -u ampere-window-stop \
  -u ampere-suspend-prepare -u systemd-suspend --since yesterday
virsh -c qemu:///system list --all
```

After resume, verify Ready nodes, one running Debezium task, and a PostgreSQL slot that is active with retained WAL available. A successful connector startup alone does not prove that business events were delivered. If readiness fails, inspect the failed gate before retrying. If preparation fails after stopping some VMs, check their state and restart the cluster through `ampere-window-start.service` before attempting another cycle.
