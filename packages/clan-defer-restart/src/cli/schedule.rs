use std::{
    collections::BTreeSet,
    ffi::OsString,
    fs, io,
    path::{Path, PathBuf},
};

use command_run::Command;
use miette::{miette, IntoDiagnostic, WrapErr};
use shell_quote::{QuoteExt, Sh};
use tracing::{debug, info, instrument, warn};
use usage_rs::{Args, Run};

use super::hold::resolve_lock;
use crate::{
    compare::{classify_unit, escalate, normalize_unit_name, UnitComparison},
    error::Result,
};

const PROFILES_DIR: &str = "/nix/var/nix/profiles";

/// Schedule changes and retry pending actions for the listed units.
/// The caller holds the deploy lock while scheduling and releases it afterwards.
#[derive(Args)]
pub(crate) struct Schedule {
    /// Command and arguments to run under the lock before any actions.
    /// End with another flag or --. A nonzero exit skips all actions.
    #[usage(long, variadic)]
    before: Vec<String>,

    /// Previous system toplevel (default: previous system profile generation)
    #[usage(long)]
    old: Option<PathBuf>,

    /// New system toplevel
    #[usage(long, default = "/run/current-system")]
    new: PathBuf,

    #[usage(
        long,
        env = "CLAN_DEFER_RESTART_RUNTIME_DIR",
        default = "/run/clan-defer-restart"
    )]
    runtime_dir: PathBuf,

    #[usage(long, env = "CLAN_DEFER_RESTART_LOCK")]
    lock: Option<PathBuf>,

    /// Unit names (with or without `.service`)
    units: Vec<String>,
}

impl Run for Schedule {
    type Output = Result<()>;

    fn run(self) -> Self::Output {
        if self.units.is_empty() {
            return Err(miette!("schedule requires at least one unit name"));
        }

        let lock = resolve_lock(&self.runtime_dir, self.lock)
            .wrap_err("failed to schedule deferred restart")?;
        cmd_schedule(self.old, &self.new, &lock, &self.units, &self.before)
    }
}

#[instrument(skip_all, fields(
    new = %new.display(),
    lock = %lock_file.display(),
    units = ?units,
))]
fn cmd_schedule(
    old: Option<PathBuf>,
    new: &Path,
    lock_file: &Path,
    units: &[String],
    before: &[String],
) -> Result<()> {
    let new = new
        .canonicalize()
        .into_diagnostic()
        .wrap_err_with(|| format!("failed to resolve --new {}", new.display()))?;
    debug!(new = %new.display(), "resolved --new toplevel");

    let old = match old {
        Some(path) => {
            let resolved = path
                .canonicalize()
                .into_diagnostic()
                .wrap_err_with(|| format!("failed to resolve --old {}", path.display()))?;
            debug!(old = %resolved.display(), "resolved --old toplevel");
            resolved
        }
        None => {
            match previous_system_profile(&new).wrap_err("failed to schedule deferred restart")? {
                Some(path) => {
                    info!(old = %path.display(), "using previous system profile as --old");
                    path
                }
                None => {
                    warn!("no previous system profile found; retrying pending actions only");
                    new.clone()
                }
            }
        }
    };

    let (restart, reload) = plan_actions(lock_file, &old, &new, units)?;
    let unit_name = format!("clan-defer-restart-{}", rand::random::<u64>());

    // Save before enqueueing so even a failed systemd-run leaves work to retry.
    restart.save(&unit_name)?;
    reload.save(&unit_name)?;
    if restart.units.is_empty() && reload.units.is_empty() {
        info!("scheduled deferred restart: nothing changed");
        return Ok(());
    }

    let script = build_action_script(&unit_name, &restart, &reload, before);
    debug!(
        transient_unit = %unit_name,
        script = %script.to_string_lossy(),
        "enqueueing flock-gated systemd-run oneshot"
    );

    // Transient oneshot outside the effect cgroup. flock blocks until hold
    // releases, then try-restart/reload runs. --no-block: return after enqueue.
    // The system manager's default PATH lacks rm on NixOS. Use the active
    // system's tools for both systemctl and pending file cleanup.
    let mut cmd = Command::with_args(
        "systemd-run",
        [
            OsString::from("--no-block"),
            OsString::from("--collect"),
            OsString::from("--expand-environment=no"),
            OsString::from("--setenv=PATH=/run/current-system/sw/bin"),
            OsString::from("--property=Type=oneshot"),
            OsString::from(format!("--unit={unit_name}")),
            OsString::from("flock"),
            lock_file.as_os_str().to_owned(),
            OsString::from("-c"),
            script,
        ],
    );
    cmd.log_command = false;
    cmd.run()
        .into_diagnostic()
        .wrap_err("failed to invoke systemd-run")?;

    info!(
        transient_unit = %unit_name,
        restart = ?restart.units,
        reload = ?reload.units,
        "scheduled deferred actions"
    );
    Ok(())
}

fn plan_actions(
    lock_file: &Path,
    old: &Path,
    new: &Path,
    units: &[String],
) -> Result<(Pending, Pending)> {
    let mut restart = Pending::load(lock_file.with_added_extension("restart"))?;
    let mut reload = Pending::load(lock_file.with_added_extension("reload"))?;

    // Only the current deployment decides which units are still managed.
    // A restart also applies any outstanding reload for the same unit.
    for unit in units {
        let name = normalize_unit_name(unit)?;
        let Some(change) = classify_unit(old, new, unit)? else {
            info!(unit = %name, "skip: missing on old or new system");
            continue;
        };
        let pending = if restart.previous.contains(&name) {
            UnitComparison::NeedsRestart
        } else if reload.previous.contains(&name) {
            UnitComparison::NeedsReload
        } else {
            UnitComparison::Equal
        };
        let action = escalate(change, pending);
        info!(unit = %name, ?change, ?pending, ?action, "deferred unit");
        match action {
            UnitComparison::NeedsRestart => restart.units.insert(name),
            UnitComparison::NeedsReload => reload.units.insert(name),
            UnitComparison::Equal => continue,
        };
    }

    Ok((restart, reload))
}

/// One file per systemctl transaction. The first line identifies the queued
/// job, followed by one normalized service name per line. A reboot starts
/// fresh services and clears the default runtime directory.
struct Pending {
    path: PathBuf,
    previous: BTreeSet<String>,
    units: BTreeSet<String>,
}

impl Pending {
    fn load(path: PathBuf) -> Result<Self> {
        let previous = match fs::read_to_string(&path) {
            Ok(data) => data.lines().skip(1).map(str::to_owned).collect(),
            Err(err) if err.kind() == io::ErrorKind::NotFound => BTreeSet::new(),
            Err(err) => {
                return Err(err)
                    .into_diagnostic()
                    .wrap_err("reading deferred actions")
            }
        };
        Ok(Self {
            path,
            previous,
            units: BTreeSet::new(),
        })
    }

    fn save(&self, job: &str) -> Result<()> {
        if self.units.is_empty() {
            if !self.previous.is_empty() {
                fs::remove_file(&self.path).into_diagnostic()?;
            }
            return Ok(());
        }
        let mut data = job.to_owned();
        for name in &self.units {
            data.push('\n');
            data.push_str(name);
        }
        data.push('\n');
        let tmp = self.path.with_added_extension("tmp");
        fs::write(&tmp, data).into_diagnostic()?;
        fs::rename(tmp, &self.path).into_diagnostic()?;
        Ok(())
    }
}

fn build_action_script(
    job: &str,
    restart: &Pending,
    reload: &Pending,
    before: &[String],
) -> OsString {
    let mut script = OsString::new();
    for arg in before {
        script.push_quoted(Sh, arg.as_str());
        script.push(" ");
    }
    if !before.is_empty() {
        script.push("|| exit 1; ");
    }
    for (action, pending) in [("try-restart", restart), ("reload", reload)] {
        if pending.units.is_empty() {
            continue;
        }
        // A newer deploy may have acquired the lock before this job did.
        // Never run or clear its actions using an older effect's result.
        script.push("file=");
        script.push_quoted(Sh, pending.path.as_os_str());
        script.push(r#"; read -r owner < "$file" && [ "$owner" = "#);
        script.push_quoted(Sh, job);
        script.push(" ] || exit 0; systemctl ");
        script.push(action);
        script.push(" --");
        for unit in &pending.units {
            script.push(" ");
            script.push_quoted(Sh, unit.as_str());
        }
        script.push(r#" && rm -- "$file" || exit 1; "#);
    }
    script
}

/// Newest `system-*-link` whose resolved path differs from `new`.
#[instrument(skip_all, fields(new = %new.display()))]
fn previous_system_profile(new: &Path) -> Result<Option<PathBuf>> {
    let profiles = Path::new(PROFILES_DIR);
    if !profiles.is_dir() {
        return Err(miette!(
            "profiles directory {} does not exist",
            profiles.display()
        ));
    }

    let mut generations = Vec::new();
    for entry in fs::read_dir(profiles)
        .into_diagnostic()
        .wrap_err_with(|| format!("failed to read {}", profiles.display()))?
    {
        let entry = entry.into_diagnostic()?;
        let name = entry.file_name();
        let Some(name) = name.to_str() else {
            continue;
        };
        let Some(gen) = parse_system_generation(name) else {
            continue;
        };
        generations.push((gen, entry.path()));
    }

    generations.sort_by_key(|(gen, _)| *gen);
    generations.reverse();
    debug!(
        candidates = generations.len(),
        "scanning system profile generations"
    );

    for (gen, path) in generations {
        let Ok(resolved) = path.canonicalize() else {
            debug!(generation = gen, path = %path.display(), "skip unresolvable profile link");
            continue;
        };
        if resolved != new {
            debug!(
                generation = gen,
                path = %resolved.display(),
                "selected previous system profile"
            );
            return Ok(Some(resolved));
        }
    }

    Ok(None)
}

fn parse_system_generation(name: &str) -> Option<u64> {
    // system-42-link
    let rest = name.strip_prefix("system-")?.strip_suffix("-link")?;
    rest.parse().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retries_survive_failed_checks_and_clear_each_successful_transaction() {
        let dir = std::env::temp_dir().join(format!("defer test {}", rand::random::<u64>()));
        let units = ["a".to_owned(), "b".to_owned()];
        let lock = dir.join("deploy.lock");
        let files = dir.join("etc/systemd/system");
        fs::create_dir_all(&files).unwrap();
        for unit in &units {
            fs::write(
                files.join(format!("{unit}.service")),
                "[Service]\nExecStart=/bin/true\n",
            )
            .unwrap();
        }
        let (mut restart, mut reload) = plan_actions(&lock, &dir, &dir, &units).unwrap();
        restart.units.insert("a.service".into());
        reload.units.insert("b.service".into());
        let run = |job, restart: &Pending, reload: &Pending, before: &[String]| {
            let mut command = OsString::from("systemctl() { test \"$1\" = try-restart; }; ");
            command.push(build_action_script(job, restart, reload, before));
            std::process::Command::new("/bin/sh")
                .arg("-c")
                .arg(command)
                .status()
                .unwrap()
        };
        restart.save("first").unwrap();
        reload.save("first").unwrap();
        assert!(!run(
            "first",
            &restart,
            &reload,
            &["false".into(), "; exit 0".into()]
        )
        .success());

        // The next deployment compares two identical generations.
        let (retry, refresh) = plan_actions(&lock, &dir, &dir, &units).unwrap();
        assert_eq!(retry.units, restart.units);
        assert_eq!(refresh.units, reload.units);
        retry.save("second").unwrap();
        refresh.save("second").unwrap();
        assert!(run("first", &restart, &reload, &[]).success());
        assert!(restart.path.exists());
        assert!(!run("second", &retry, &refresh, &[]).success());

        let (retry, refresh) = plan_actions(&lock, &dir, &dir, &units).unwrap();
        assert!(retry.units.is_empty());
        assert_eq!(refresh.units, reload.units);
        fs::remove_dir_all(dir).unwrap();
    }
}
