# Music Assistant: one library/queue over Navidrome (Open Subsonic) and Apple
# Music, played out to the HomePod minis over AirPlay, with scrobbling.
#
# Only the package, provider dependencies and networking are declarative; the
# sources, players and users themselves live in MA's own database (dataDir).
#
# After the first switch, in the web UI:
#   * add Navidrome as an Open Subsonic source (http://127.0.0.1:<navidrome
#     port>, plus a user). Use a dedicated Navidrome account for MA if
#     ListenBrainz scrobbling is enabled there, or plays are counted twice:
#     MA's own scrobbler covers everything MA plays, the Navidrome one the
#     in-app plays.
#   * the HomePods show up by themselves; in the Home app allow "Everyone on
#     the same network" for AirPlay, and press Setup in the player settings if
#     a pod asks for the PIN pairing.
#   * Apple Music needs a browser hand-back to MA's own address: temporarily
#     allow 8095 from the LAN, sign in at http://192.168.0.45:8095, then drop
#     the rule again. The token expires after 180 days and has to be renewed.
#   * Apple Music catalog playback needs a Widevine CDM (client_id.bin and
#     private_key.pem in /usr/local/bin/widevine_cdm). MA ships none, and
#     without them only radio and unencrypted uploads/iTunes Match play. Keep
#     the files out of the store (sops secret + BindReadOnlyPaths, or an
#     activation step); they are not installed by this module.
#   * behind Caddy, set Internal URL in the system settings to
#     https://music-assistant.eter.davidslt.es:443, otherwise clients are told
#     to fetch streams from http://<ip>:8095 and the mobile app rejects it.
{ lib, ... }:
let
  # Library database, caches and UI config. The root filesystem is a small
  # ext4 SSD, so keep it on the pool next to the other app databases (whose
  # 64K recordsize suits SQLite).
  dataDir = "/srv/appdata/music-assistant";
in
{
  services.music-assistant = {
    enable = true;

    # Pulls in the Python dependencies for these providers only; sources and
    # players still have to be added in the UI. apple_music brings pywidevine,
    # airplay brings airplay-cli, and the two scrobblers their clients.
    providers = [
      "opensubsonic" # Navidrome
      "airplay" # HomePod minis
      "apple_music"
      "subsonic_scrobble" # report MA plays back to Navidrome
      "listenbrainz_scrobble" # scrobble what Navidrome does not see
    ];

    extraOptions = [
      "--config"
      dataDir
    ];
  };

  # The module runs MA as a DynamicUser, whose transient UID cannot own a
  # directory on the pool. Use a static user instead, like the other media
  # services, so the data dir has a stable owner.
  systemd.services.music-assistant = {
    serviceConfig = {
      DynamicUser = lib.mkForce false;
      User = "music-assistant";
      Group = "music-assistant";
    };
    environment.HOME = lib.mkForce dataDir;
    # appdata is a separate ZFS dataset: don't let a zfs-import restart start
    # MA inside the window where the pool is unmounted (as with navidrome).
    unitConfig.RequiresMountsFor = [ dataDir ];
  };

  users.groups.music-assistant = { };
  users.users.music-assistant = {
    isSystemUser = true;
    group = "music-assistant";
    home = dataDir;
  };

  systemd.tmpfiles.rules = [ "d ${dataDir} 0700 music-assistant music-assistant -" ];

  # HomePods are LAN-only over AirPlay, and players (including the phone app,
  # which can play locally) fetch audio from the stream server. Keep both off
  # every other interface; the web UI is only reachable through Caddy.
  networking.firewall.interfaces."enp2s0" = {
    allowedTCPPorts = [
      7000 # AirPlay control
      8097 # stream server
    ];
    allowedUDPPorts = [ 5353 ]; # mDNS replies for AirPlay discovery
    allowedUDPPortRanges = [
      {
        from = 32768;
        to = 65535;
      } # AirPlay 2 return path
    ];
  };
  networking.firewall.interfaces."tailscale0".allowedTCPPorts = [ 8097 ];
}
