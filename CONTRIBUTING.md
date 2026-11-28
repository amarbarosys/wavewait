# Contributing

Bug reports, fixes, new probes and new checks are welcome.

## Report a bug

Open an issue with the command you ran, the output (a `FAIL ...` or `WARN ...` line is enough), your ROCm and Mojo
versions, and the GPU or phone model. For a wrong table, attach a trimmed capture directory (`tools/att-trim.sh RUNDIR
OUT [N]` cuts one) after removing anything you do not want public.

Security problems go through private reporting instead, see [SECURITY.md](SECURITY.md).

## Send a change

1. Run `./check.sh` (CPU only: builds `build/wavewait`, checks every committed capture against AMD's own decoder
   output, the golden tables, cycle conservation, diff, budget and the phone fixtures). It must end with an
   `ok wavewait: ...` line. The captures themselves need the GPU and ROCm; the check does not.
2. A fix comes with a check in `check.sh` that fails without it, or a fixture it runs on. A new analysis comes with a
   row in the README table naming what `check.sh` verifies for it.
3. A speed or memory claim comes with before and after numbers on the same capture.
4. Update the docs the change touches: `README.md`, `build/wavewait --help` (the `USAGE` text in `src/wavewait.mojo`),
   `skills/wavewait/SKILL.md`, `CHANGELOG.md`.
5. Phone work: read the Safety rules in `docs/DEVICES.md` first. One phone, one probe, `timeout` on every adb call, no writes to
   `/sys/class/kgsl/*`.

Keep pull requests to one concern and match the style of the file you edit. Sign off every commit
(`git commit -s`): the `Signed-off-by` line certifies the
[Developer Certificate of Origin](https://developercertificate.org/), and your work is licensed under the project's
license (see the license file in the repository root). Participation follows the
[Code of Conduct](CODE_OF_CONDUCT.md).
