# Linux audit daemon for the NixOS hosts. The rules cover the surfaces the
# October 2026 user-level backdoor touched (identity/privilege changes, SSH
# keys, systemd units) and give an execution trail for david (uid 1000), the
# only interactive user on these machines. auditd logs to /var/log/audit and
# the syslog plugin forwards the events to journald.
_: {
  security.auditd = {
    enable = true;
    plugins.syslog.active = true;

    # auditd logs in /var/log/audit on the root filesystem; keep it bounded.
    # space_left must stay above admin_space_left (the module asserts this).
    settings = {
      max_log_file = 20;
      max_log_file_action = "ROTATE";
      num_logs = 5;
      space_left = 500;
      admin_space_left = 250;
      space_left_action = "SYSLOG";
      admin_space_left_action = "SUSPEND";
    };
  };

  security.audit.rules = [
    # Every command executed by david.
    "-a always,exit -F arch=b64 -S execve -F uid=1000 -k exec_david"

    # Identity, privilege and sudoers changes.
    "-w /etc/passwd -p wa -k identity"
    "-w /etc/group -p wa -k identity"
    "-w /etc/shadow -p wa -k identity"
    "-w /etc/sudoers -p wa -k sudoers"

    # SSH daemon configuration and authorized keys.
    "-w /etc/ssh/sshd_config -p wa -k ssh"
    "-w /etc/ssh/authorized_keys.d -p wa -k ssh_keys"

    # systemd unit files are the persistence mechanism the backdoor used.
    "-w /etc/systemd/system -p wa -k systemd_units"
  ];
}
