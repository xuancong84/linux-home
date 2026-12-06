#!/bin/bash
# Minimize background disk log/journal/crash-dump writes to prolong disk life.
# Usage: logging-disable.sh            apply
#        logging-disable.sh restore    undo everything done by this script
# Needs root (re-execs itself with sudo). Changes are reversible:
#   - journald  : drop-in -> RAM-only journal (Storage=volatile), no syslog forwarding
#   - coredump  : drop-in -> don't store core dumps
#   - sysctl    : drop-in -> lazier dirty-page writeback (fewer, larger flushes)
#   - journald  : ALSO fully stopped + masked together with its sockets (/dev/log, audit, ...),
#                 so nothing is logged at all; `restore` unmasks and starts them again
#   - services  : stop+disable rsyslog/apport/whoopsie/sysstat/atop/... only if currently enabled
#                 (list remembered in $STATE so restore re-enables exactly those)
# Not touched: auditd (security), fstab (add `noatime` yourself if desired).

[ $EUID -ne 0 ] && exec sudo "$0" "$@"

JD=/etc/systemd/journald.conf.d/99-logging-disable.conf
CD=/etc/systemd/coredump.conf.d/99-logging-disable.conf
SC=/etc/sysctl.d/99-logging-disable.conf
STATE=/var/lib/logging-disable.state
# journald is static (can't be 'disabled'), so it is masked; sockets first or they'd re-activate it
JUNITS="systemd-journald.socket systemd-journald-dev-log.socket systemd-journald-audit.socket
        systemd-journald@.socket systemd-journald@.service systemd-journal-flush.service systemd-journald.service"
SERVICES="rsyslog apport whoopsie sysstat atop atopacct popularity-contest"

case "$1" in
restore)
	rm -fv $JD $CD $SC
	if [ -f $STATE ]; then
		while read s; do
			systemctl enable --now $s 2>&1 | tail -1
		done <$STATE
		rm -f $STATE
	fi
	sysctl --system >/dev/null
	systemctl unmask $JUNITS
	systemctl daemon-reload
	systemctl start systemd-journald.socket systemd-journald-dev-log.socket systemd-journald.service
	systemctl restart systemd-journald
	systemctl start systemd-journal-flush.service
	echo "Restored. (Journal flushes back to /var/log/journal if that directory exists.)"
	;;
""|apply)
	mkdir -p $(dirname $JD) $(dirname $CD)
	cat >$JD <<EOT
[Journal]
Storage=volatile
RuntimeMaxUse=64M
ForwardToSyslog=no
ForwardToKMsg=no
ForwardToWall=no
Audit=no
EOT
	cat >$CD <<EOT
[Coredump]
Storage=none
ProcessSizeMax=0
EOT
	cat >$SC <<EOT
# written by logging-disable.sh
vm.dirty_writeback_centisecs = 6000
vm.dirty_expire_centisecs = 12000
vm.dirty_ratio = 40
vm.dirty_background_ratio = 20
EOT
	sysctl -q -p $SC
	touch $STATE
	for s in $SERVICES; do
		if systemctl is-enabled --quiet $s 2>/dev/null || systemctl is-active --quiet $s 2>/dev/null; then
			grep -qx $s $STATE || echo $s >>$STATE
			systemctl disable --now $s 2>&1 | tail -1
		fi
	done
	systemctl mask --now $JUNITS 2>&1 | grep -v '^Created symlink'
	echo "Done. journald is stopped+masked: nothing is logged (some services may warn that they"
	echo "can't connect stdout to the journal; that is harmless). Undo: $0 restore"
	echo "Disabled services: $(tr '\n' ' ' <$STATE)"
	;;
*)
	echo "Usage: $0 [restore]"; exit 1 ;;
esac
