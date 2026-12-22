"""Helper for the "Migrate Secrets to OpenBao" workflow. Never prints a secret value.

  body    <export.json>                  -> KV v2 write body {"data": {...}} on stdout
  compare <export.json> <readback.json>  -> exit 1 unless OpenBao holds exactly the same pairs

export.json is `infisical export --format=json`: a list of {"key", "value"} objects (a plain
{"KEY": "value"} object is accepted too).
"""
import json
import sys


def load_export(path):
    raw = json.load(open(path))
    if isinstance(raw, dict):
        pairs = raw
    elif isinstance(raw, list) and all(isinstance(i, dict) and "key" in i and "value" in i for i in raw):
        pairs = {i["key"]: i["value"] for i in raw}
    else:
        sys.exit("unrecognised Infisical export shape (values not shown)")
    if not pairs:
        sys.exit("Infisical export is empty; refusing to write an empty secret")
    return pairs


def main(argv):
    if argv[1:2] == ["body"] and len(argv) == 3:
        json.dump({"data": load_export(argv[2])}, sys.stdout)
    elif argv[1:2] == ["compare"] and len(argv) == 4:
        want = load_export(argv[2])
        got = json.load(open(argv[3]))["data"]["data"]
        missing = sorted(set(want) - set(got))
        extra = sorted(set(got) - set(want))
        differ = sorted(k for k in set(want) & set(got) if want[k] != got[k])
        print(f"{len(want)} keys in Infisical, {len(got)} in OpenBao")
        print("keys: " + ", ".join(sorted(got)))
        if missing or extra or differ:
            sys.exit(f"MISMATCH missing={missing} extra={extra} value_differs={differ}")
        print("all values match")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
