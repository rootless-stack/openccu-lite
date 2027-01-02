"""Compare rendered Compose services with Podman-generated user units."""

import json
import os
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
QUADLET = ROOT / "quadlet"
LAN_MEMBERS = {"occulited", "hmipserver", "rfd", "hs485d"}


def compose(bmcond, lan):
    cmd = ["docker", "compose", "--env-file", "/dev/null", "-f", "docker-compose.yml"]
    if bmcond:
        cmd.extend(["-f", f"compose.{bmcond}.example.yml"])
    else:
        cmd.extend(["--profile", "langw"])
    if not lan:
        cmd.extend(["-f", "compose.host.yml"])
    env = {k: v for k, v in os.environ.items() if not k.startswith(("OPENCCU_", "BMCOND_", "COMPOSE_", "OCCULITED_"))}
    return json.loads(subprocess.check_output([*cmd, "config", "--format", "json"], cwd=ROOT, env=env))


def units(bmcond, lan):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for unit in QUADLET.glob("*.container"):
            shutil.copy(unit, root)

        def drop_in(service, source):
            dest = root / f"openccu-{service}.container.d"
            dest.mkdir(exist_ok=True)
            shutil.copy(QUADLET / source, dest / Path(source).name.removesuffix(".example"))

        if bmcond == "bmcond-dual":
            shutil.copy(QUADLET / "optional/openccu-bmcond.container", root)
            for service in ("radio-init", "rfd", "hmipserver"):
                drop_in(service, f"drop-ins/openccu-{service}-dual.conf.example")
        elif bmcond:
            for service in ("radio-init", "rfd"):
                drop_in(service, "drop-ins/openccu-radio-init-radioless.conf.example")
            drop_in("hmipserver", "drop-ins/openccu-hmipserver-bmcond.conf.example")
        if lan:
            shutil.copy(QUADLET / "lan/openccu-lan.pod.example", root / "openccu-lan.pod")
            for service in LAN_MEMBERS:
                drop_in(service, "lan/member.conf")

        cmd = [
            os.environ.get("ENGINE", "podman"),
            "run",
            "--rm",
            "--network",
            "none",
            "-v",
            f"{root}:/units:ro",
            "-e",
            "QUADLET_UNIT_DIRS=/units",
            os.environ["PODMAN"],
            "/usr/libexec/podman/quadlet",
            "-dryrun",
            "-user",
        ]
        output = subprocess.check_output(cmd, text=True)
    return dict(re.findall(r"^---openccu-([\w-]+)\.service---\n(.*?)(?=^---|\Z)", output, re.MULTILINE | re.DOTALL))


def values(unit, key):
    # systemd list directives can be repeated or cleared by a drop-in.
    result = []
    for value in re.findall(rf"^{key}=(.*)$", unit, re.MULTILINE):
        if not value:
            result.clear()
        else:
            result.append(value)
    return result


def tmpfs(spec):
    path, options = spec.split(":")
    return path, frozenset(options.split(",")) - {"notmpcopyup"}


class Deployment(unittest.TestCase):
    def test_boot_anchor(self):
        anchor = (ROOT / "systemd/openccu.service").read_text()
        self.assertIn("default.target", values(anchor, "WantedBy"))
        self.assertEqual(values(anchor, "RemainAfterExit"), ["yes"])

    def test_services(self):
        for bmcond in (None, "bmcond", "bmcond-dual"):
            for lan in (False, True):
                config = compose(bmcond, lan)
                services = config["services"]
                for volume in ("openccu-run", "openccu-var"):
                    self.assertEqual(config["volumes"][volume]["driver_opts"]["type"], "tmpfs")
                collector = services["log-collector"]
                self.assertEqual(collector["logging"]["driver"], "local")
                self.assertEqual(collector["ports"][0]["host_ip"], "127.0.0.1")
                for name, service in services.items():
                    if name != "log-collector":
                        self.assertEqual(service["logging"]["driver"], "fluentd")
                        self.assertEqual(service["logging"]["options"]["fluentd-async"], "true")
                generated = units(bmcond, lan)
                # The LAN relay is checked by tests/lan.sh. Driverless Compose
                # omits units that systemd skips via radio-plan conditions.
                if lan:
                    generated.pop("lan-pod")
                omitted = {"multimacd", "hmlangw"} if bmcond else set()
                self.assertEqual(services.keys() - {"lan", "log-collector"}, generated.keys() - omitted)
                for name, unit in generated.items():
                    with self.subTest(bmcond=bmcond, lan=lan, service=name):
                        if name not in ("radio-init", "occulited", "bmcond"):
                            conditions = [f"%t/openccu-lite/run/radio/{name}.enabled"]
                            if name == "hmipserver":
                                conditions = (
                                    []
                                    if bmcond == "bmcond"
                                    else [*conditions, "!%t/openccu-lite/run/radio/hmipserver.fatal"]
                                )
                            self.assertCountEqual(values(unit, "ConditionPathExists"), conditions)
                        if name not in omitted:
                            self.compare_service(name, services[name], unit, lan, bmcond)

    def compare_service(self, name, service, unit, lan, bmcond):
        # Decode systemd's space escape inside quoted Podman arguments.
        argv = shlex.split(values(unit, "ExecStart")[-1].replace(r"\x20", " "))

        def options(flag):
            return [argv[i + 1] for i, arg in enumerate(argv) if arg == flag]

        self.assertEqual(options("--name"), [service["container_name"]])
        self.assertEqual(argv[-2:], [service["image"], *service["command"]])
        self.assertEqual(options("--user"), [service["user"]])
        self.assertEqual(service["entrypoint"], ["/usr/libexec/openccu-lite/compose-start.sh"])
        self.assertTrue(service["read_only"] and "--read-only" in argv)
        self.assertIn("--security-opt=no-new-privileges", argv)
        self.assertIn("no-new-privileges:true", service["security_opt"])
        self.assertEqual(options("--cap-drop"), ["all"])
        self.assertEqual(service["cap_drop"], ["ALL"])
        self.assertFalse(service.get("privileged") or service.get("cap_add"))
        self.assertFalse({"--privileged", "--cap-add"} & set(argv))

        if lan and name in LAN_MEMBERS:
            self.assertEqual(service["network_mode"], "service:lan")
            self.assertIn("%t/openccu-lan-pod.pod-id", options("--pod-id-file"))
            self.assertFalse(options("--network"))
        else:
            self.assertEqual(options("--network"), [service["network_mode"]])
        self.assertCountEqual(options("--device"), [f"{d['source']}:{d['target']}" for d in service.get("devices", [])])
        self.assertCountEqual(map(tmpfs, options("--tmpfs")), map(tmpfs, service["tmpfs"]))
        sources = {
            "openccu-logs": "%t/openccu-lite/logs",
            "openccu-run": "%t/openccu-lite/run",
            "openccu-var": "%t/openccu-lite/var",
        }
        mounts = []
        for mount in service["volumes"]:
            if mount["type"] == "volume":
                self.assertTrue(mount["volume"]["nocopy"])
                self.assertIn(mount["source"], sources)
                source = sources[mount["source"]]
            else:
                self.assertEqual(mount["type"], "bind")
                self.assertEqual(Path(mount["source"]).resolve(), (ROOT / "data").resolve())
                source = "%h/data"
            mode = "ro,z" if mount.get("read_only") else "z"
            mounts.append(f"{source}:{mount['target']}:{mode}")
        self.assertEqual(options("--log-driver"), ["k8s-file"])
        self.assertCountEqual(options("--log-opt"), ["path=%t/openccu-lite/logs/%N.log", "max-size=256kb"])
        self.assertIn("/usr/bin/install -d -m 0700 %t/openccu-lite/logs", values(unit, "ExecStartPre"))
        if name == "occulited":
            self.assertIn("%t/openccu-lite/logs:/run/openccu-logs:ro,z", mounts)
        self.assertCountEqual(options("-v"), mounts)
        if name == "multimacd":
            for limit in ("nofile", "rtprio"):
                value = int(values(unit, "Limit" + limit.upper())[-1])
                self.assertEqual(service["ulimits"][limit], {"soft": value, "hard": value})
        if bmcond == "bmcond-dual" and name in {"radio-init", "hmipserver", "rfd"}:
            self.assertIn("BMCOND_DUAL=1", options("--env"))
            self.assertEqual(service["environment"]["BMCOND_DUAL"], "1")
            self.assertNotIn("BMCOND_ARGS", service["environment"])
            self.assertFalse(options("--device"))
        if name == "bmcond":
            self.assertIn("BMCOND_ARGS=" + service["environment"]["BMCOND_ARGS"], options("--env"))
        if bmcond == "bmcond" and name == "hmipserver":
            self.assertIn("BMCOND_ARGS=" + service["environment"]["BMCOND_ARGS"], options("--env"))
            self.assertEqual(service["environment"]["BMCOND_API_BIND"], "127.0.0.1")

        self.assertIn("openccu.service", values(unit, "WantedBy"))
        self.assertIn("openccu.service", " ".join(values(unit, "PartOf")).split())
        self.assertEqual(service["restart"], "unless-stopped")
        health = service["healthcheck"]["test"]
        deps = service.get("depends_on", {})
        after = " ".join(values(unit, "After")).split()
        if name == "bmcond":
            self.assertFalse(deps)
            self.assertNotIn("openccu-radio-init.service", after)
            self.assertFalse(values(unit, "ConditionPathExists"))
            self.assertIn("%t/openccu-lite/var", " ".join(values(unit, "ExecStartPre")).split())
        if name == "radio-init":
            dual = bmcond == "bmcond-dual"
            self.assertEqual(set(deps), {"bmcond"} if dual else set())
            self.assertEqual("openccu-bmcond.service" in after, dual)
            if dual:
                self.assertIn("openccu-bmcond.service", values(unit, "Wants"))
                self.assertEqual(deps["bmcond"]["condition"], "service_started")
                self.assertFalse(deps["bmcond"]["required"])
            directories = " ".join(values(unit, "ExecStartPre")).split()
            for path in ("%t/openccu-lite/run", "%t/openccu-lite/var"):
                self.assertIn(path, directories)
            if dual:
                self.assertEqual(values(unit, "Type")[-1], "notify")
                self.assertEqual(values(unit, "RemainAfterExit")[-1], "no")
                self.assertIn("--sdnotify=healthy", argv)
                for flag in ("--health-cmd", "--health-startup-cmd"):
                    self.assertEqual(json.loads(options(flag)[0]), ["test", "-e", "/tmp/radio/ready"])
            else:
                self.assertEqual(values(unit, "Type"), ["oneshot"])
                self.assertEqual(values(unit, "RemainAfterExit"), ["yes"])
            self.assertEqual(health, ["CMD", "test", "-e", "/run/occulite/compose-ready"])
            return

        if name != "bmcond":
            self.assertEqual(deps["radio-init"]["condition"], "service_healthy")
            self.assertIn("openccu-radio-init.service", after)
        if name in {"rfd", "hmipserver", "occulited"}:
            self.assertIn("openccu-radio-init.service", values(unit, "Requires"))
        # Ordering after a skipped systemd unit does not start it. Compose
        # removes that dependency entirely in the driverless profile.
        ordered = {dep.removeprefix("openccu-").removesuffix(".service") for dep in after if dep.startswith("openccu-")}
        if bmcond:
            ordered.discard("multimacd")
        if "lan-pod" in ordered:
            ordered.remove("lan-pod")
            ordered.add("lan")
        self.assertEqual(deps.keys(), ordered)
        for dep in ordered:
            self.assertEqual(deps[dep]["required"], dep != "bmcond")
        if bmcond == "bmcond-dual" and name in {"rfd", "hmipserver"}:
            self.assertEqual(deps["bmcond"]["condition"], "service_started")
            self.assertIn("openccu-bmcond.service", values(unit, "PartOf"))
        if "multimacd" in ordered:
            self.assertEqual(deps["multimacd"]["condition"], "service_started")
        self.assertEqual(values(unit, "Restart"), ["always" if name == "occulited" else "on-failure"])
        self.assertEqual("--sdnotify=healthy" in argv, name != "bmcond")
        self.assertEqual(options("--health-on-failure"), ["kill"])
        probe = json.loads(options("--health-cmd")[0])
        if name != "bmcond":
            self.assertEqual(json.loads(options("--health-startup-cmd")[0]), probe)
        if name == "occulited" or (bmcond == "bmcond-dual" and name in {"rfd", "hmipserver", "bmcond"}):
            self.assertEqual(health, ["CMD", *probe])
        else:
            # Compose also treats an intentionally dormant service as healthy.
            if probe == ["grep", "-q", name, "/proc/1/cmdline"]:
                probe = ["pgrep", "-x", name]
            check = shlex.join(probe)
            if name == "hmipserver":
                check = f"(test ! -e /tmp/hmipserver-fatal && {check})"
            self.assertEqual(health, ["CMD-SHELL", "test -e /tmp/disabled || " + check])


if __name__ == "__main__":
    unittest.main()
