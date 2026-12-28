"""Exercise the actual Linux job contract, including command and upload wiring."""
from copy import deepcopy
from pathlib import Path
import yaml


def check(workflow):
    # PyYAML's YAML 1.1 resolver reads an unquoted "on" as True.
    assert workflow.get("on", workflow.get(True)) == {"pull_request": None, "push": {"branches": ["main"]}}
    assert workflow["permissions"] == {"contents": "read"}
    job = workflow["jobs"]["check"]
    assert job["runs-on"] == "ubuntu-24.04" and job["timeout-minutes"] == 300
    assert job.get("permissions", workflow["permissions"]) == {"contents": "read"}
    assert job["strategy"] == {"fail-fast": False, "matrix": {"command": ["test", "verify"]}}
    assert not job.get("continue-on-error") and "if" not in job
    env = job["env"]
    assert all(env[key] == "2" for key in ["BUILD_JOBS", "MODEL_JOBS", "EXEC_JOBS"])
    assert env["PR_HEAD"] == "${{ github.event.pull_request.head.sha || github.sha }}"
    assert env["WORKFLOW_URL"] == "${{ github.server_url }}/${{ github.repository }}/actions/runs/${{ github.run_id }}"
    checkout, setup, run, conclusion, upload = job["steps"]
    assert checkout == {"uses": "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
                        "with": {"fetch-depth": 0, "persist-credentials": False}}
    assert "python3-markdown" in setup["run"] and "python3-yaml" in setup["run"]
    assert run == {"name": "Run project command",
                   "run": './tools/verify-release ${{ matrix.command }} "$RUNNER_TEMP/evidence"'}
    assert conclusion["if"] == "always()"
    assert conclusion["run"].splitlines() == [
        'mkdir -p "$RUNNER_TEMP/evidence"',
        """printf '%s\\n' "workflow=$WORKFLOW_URL" "tested=$GITHUB_SHA" "head=$PR_HEAD" "checks=${{ job.status }}" >> "$RUNNER_TEMP/evidence/summary.txt" """.rstrip(),
        'cat "$RUNNER_TEMP/evidence/summary.txt" >> "$GITHUB_STEP_SUMMARY"']
    assert upload == {"uses": "actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9",
                      "if": "always()",
                      "with": {"name": "hekate-${{ matrix.command }}-${{ github.sha }}-${{ github.run_attempt }}",
                               "path": "${{ runner.temp }}/evidence", "if-no-files-found": "error"}}


def controls():
    workflow = yaml.safe_load(Path(".github/workflows/linux.yml").read_text())
    check(workflow)
    for name, mutate in [
        ("empty job", lambda steps: steps.clear()),
        ("missing command", lambda steps: steps.pop(2)),
        ("wrong mode", lambda steps: steps[2].update(run="./tools/verify-release test")),
        ("missing upload", lambda steps: steps.pop()),
        ("wrong evidence", lambda steps: steps[-1]["with"].update(path=".")),
        ("lost SHA", lambda steps: steps[3].update(run="true")),
        ("success-only upload", lambda steps: steps[-1].pop("if")),
        ("shallow clone", lambda steps: steps[0]["with"].update({"fetch-depth": 1})),
    ]:
        broken = deepcopy(workflow)
        mutate(broken["jobs"]["check"]["steps"])
        try:
            check(broken)
        except (KeyError, ValueError, AssertionError):
            print("PASS workflow rejects", name)
        else:
            raise AssertionError(name)


if __name__ == "__main__":
    controls()
