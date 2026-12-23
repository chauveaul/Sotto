# The service both modules install.
package: {
  Unit = {
    Description = "Sotto dictation";
    PartOf = [ "graphical-session.target" ];
    After = [ "graphical-session.target" ];
  };
  Service = {
    ExecStart = "${package}/bin/sotto --background";
    Restart = "on-failure";
    # How GTK exits when the compositor goes away, i.e. at logout. Crashes still restart.
    SuccessExitStatus = 1;
    # Sotto never uses the network; this makes the system enforce it.
    RestrictAddressFamilies = [ "AF_UNIX" ];
    LockPersonality = true;
    NoNewPrivileges = true;
  };
  Install.WantedBy = [ "graphical-session.target" ];
}
