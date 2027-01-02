"""Offline evaluation only. Never opens a Lectern library."""
import argparse
import json
import random
from pathlib import Path


def score(predictions, outcomes):
    # Both precommitted predictions refer to the SAME future item and student-skill pair.
    frozen = {p["pair"]: p for p in predictions}
    if len(frozen) != len(predictions):
        raise ValueError("Duplicate predictions")
    eligible = {}
    for result in sorted(outcomes, key=lambda row: row["time"]):
        pair = result["pair"]
        p = frozen[pair]
        if result["time"] <= p["frozen"] or result["item"] != p["item"]:
            raise ValueError("Require one prospectively assigned holdout per pair")
        if pair in eligible:
            raise ValueError("Duplicate holdout")
        if result["seen"] or result["assisted"] or result["retry"] or result["passed"] is None:
            continue
        eligible[pair] = result["passed"]
    summary = {"eligible": len(eligible), "assigned": len(frozen)}
    for method in ("legacy", "pilot"):
        solid = [passed for pair, passed in eligible.items() if frozen[pair][method] == "Solid"]
        summary[method] = {"solid": len(solid), "passed": sum(solid),
                           "coverage": len(solid) / len(eligible) if eligible else None,
                           "pass_rate": sum(solid) / len(solid) if solid else None}
    return summary


def blind(pairs, seed):
    rng = random.Random(seed)
    sheet, key = [], {}
    for pair in pairs:
        variants = ["with", "without"]
        rng.shuffle(variants)
        code = str(len(sheet) + 1)
        key[code] = dict(zip("AB", variants))
        sheet.append({"id": code, "target": pair["target"], "gap": pair["gap"],
                      "A": pair[variants[0]], "B": pair[variants[1]],
                      "relevance_preference": "", "leakage_A": "", "leakage_B": ""})
    return sheet, key


def smoke():
    predictions = [dict(pair=i, item=i, frozen=1, legacy=old, pilot=new)
                   for i, (old, new) in enumerate([("Solid", "Shaky"), ("Shaky", "Solid"),
                                                   ("Solid", "Solid"), ("Solid", "Solid")])]
    outcomes = [dict(pair=i, item=i, time=2, seen=False, assisted=i == 2, retry=i == 3, passed=i == 1)
                for i in range(4)]
    result = score(predictions, outcomes)
    assert result["eligible"] == 2
    assert result["legacy"]["coverage"] == result["pilot"]["coverage"] == 0.5
    assert result["legacy"]["pass_rate"] == 0 and result["pilot"]["pass_rate"] == 1
    pair = {"target": "Chain rule", "gap": "Omitted inner factor",
            "with": "Differentiate ln(x² + 4).", "without": "Differentiate sin(x)."}
    sheet, key = blind([pair], 7)
    assert "with" not in sheet[0] and sheet[0]["A"] == pair[key["1"]["A"]]
    print("Synthetic checks passed. No student outcomes measured.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["smoke", "score", "blind"])
    parser.add_argument("files", nargs="*", type=Path)
    parser.add_argument("--seed", type=int)
    args = parser.parse_args()
    if args.mode == "smoke":
        smoke()
    elif args.mode == "score":
        predictions, outcomes = args.files
        print(json.dumps(score(json.loads(predictions.read_text()), json.loads(outcomes.read_text())), indent=2))
    else:
        source, reviewer, private = args.files
        sheet, key = blind(json.loads(source.read_text()), args.seed)
        for file, value in [(private, key), (reviewer, sheet)]:
            with file.open("x") as output:
                json.dump(value, output, ensure_ascii=False, indent=2)
