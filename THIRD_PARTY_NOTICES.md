# Third-party notices

USB-C Speed itself is licensed under the MIT License (see [LICENSE](LICENSE)).
It also distributes the following third-party program.

## smartctl (smartmontools)

- **Bundled version:** smartctl 7.5 (smartmontools 7.5)
- **Bundled location:** `USB-C Speed.app/Contents/Resources/smartmontools/smartctl`
- **Upstream project:** [smartmontools](https://www.smartmontools.org/)
- **Upstream source:** <https://github.com/smartmontools/smartmontools/releases/tag/RELEASE_7_5>
- **Exact source archive:** [`vendor/smartmontools/smartmontools-7.5.tar.gz`](vendor/smartmontools/smartmontools-7.5.tar.gz)
- **Source archive SHA-256:** `690b83ca331378da9ea0d9d61008c4b22dde391387b9bbad7f29387f2595f76e`
- **License:** GNU General Public License, version 2. Full text: [`vendor/smartmontools/COPYING`](vendor/smartmontools/COPYING). A copy is also included in the app next to the executable.

The bundled `smartctl` is an unmodified build of the upstream smartmontools 7.5 source.
It is compiled as a universal binary (arm64 and x86_64) for macOS 11.0 or later, with
the built-in drive database and only Apple system libraries. It is built by
[`scripts/update-smartmontools.sh`](scripts/update-smartmontools.sh); the same script
records the exact version and checksum in `vendor/smartmontools/VERSION` and
`vendor/smartmontools/SOURCE_SHA256`.

USB-C Speed runs the bundled `smartctl` only to read disk health and wear data
(`smartctl -j -a /dev/diskN`) for disks attached through USB or Thunderbolt. The app
does not modify the helper, and smartctl is licensed separately from the MIT-licensed
application code. The repository includes the corresponding source archive above so it
can be redistributed together with the binary.
