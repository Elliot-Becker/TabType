#!/usr/bin/env python3
"""Compare the real offline evaluator binaries on the same public fixtures.
Run at the candidate checkout root. Keep evaluator binaries in each build directory.
"""
import argparse
import hashlib
import json
import pathlib
import subprocess

P = pathlib.Path
PUBLIC_CASES = ["context-followups-v1", "context-quality-v2", "focused-screen-v1", "seed-v1", "quality-holdout-v1"]
HISTORY_CASES = ["scoped-writing-v1", "personal-synthetic"]
MODEL_HASH = "ff17d19ad5f8c7ddc205d1b8c6fadc360449f06a499440dce8c81db6302f19ac"

def checksum(path):
    digest = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1048576), b""):
            digest.update(block)
    return digest.hexdigest()

def metrics(results):
    shown = [r for r in results if r['score']['shown']]
    hit = [r for r in shown if r['score']['firstChunkCorrect']]
    whole = [r for r in hit if r['score']['acceptedChunks']==r['score']['shownChunks']]
    return dict(cases=len(results), shown=len(shown), matching_first_chunks=len(hit),
        wrong_first_chunks=len(shown) - len(hit), accepted_chars=sum(r['score']['acceptedChars'] for r in hit),
        fully_matching_suggestions=len(whole))

def compare(cases, runs):
    fixture = [json.loads(line) for line in cases.read_text().splitlines() if line.strip()]
    expected = [(r['id'], r['category'], r['kind'], r['truth']) for r in fixture]
    configs = []
    for run in runs:
        config = dict(run["configuration"])
        config.pop("engineBinarySHA256")
        if config.get('modelSHA256') != MODEL_HASH or config.get('casesSHA256') != checksum(cases):
            raise ValueError("Model or case mismatch")
        if cases.stem in HISTORY_CASES:
            corpus = P("eval/corpus") / cases.name
            if config.get('historySHA256') != checksum(corpus) or config.get('historyScope') != 'conversation':
                raise ValueError("Writing corpus or history scope mismatch")
        configs.append(config)
        if [(r['id'], r['category'], r['kind'], r['truth']) for r in run['results']] != expected:
            raise ValueError("Fixture correspondence mismatch")
    if configs[0] != configs[1]:
        raise ValueError("Inconsistent evaluation flags")
    a, b = [r['results'] for r in runs]
    summary = {'before': metrics(a), 'after': metrics(b),
               'changed': sum(x['suggestion'] != y['suggestion'] for x,y in zip(a,b))}
    if cases.stem == 'context-quality-v2':
        for category in ['chat','quiet-field','prose-control']:
            summary[category] = {label: metrics([r for r in results if r['category']==category])
                                 for label,results in [('before', a), ('after', b)]}
    return summary

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--before', type=P, required=True)
    parser.add_argument('--after', type=P, default=P('.build/release/tabtype-eval'))
    parser.add_argument('--model', type=P, required=True)
    parser.add_argument('--out', type=P, required=True)
    parser.add_argument('--sets', nargs='+', choices=PUBLIC_CASES + HISTORY_CASES, default=PUBLIC_CASES,
                        help="Named history sets automatically use their paired fictional corpus")
    args = parser.parse_args()
    if checksum(args.model) != MODEL_HASH:
        parser.error('Expected the Qwen3 4B Base i1 Q4_K_M weights in the bundled v2.3.0 catalog')
    args.out.mkdir(parents=True, exist_ok=True)
    summary = {}
    for stem in args.sets:
        cases = P("eval/cases") / (stem + ".jsonl")
        flags = ['run', '--model', str(args.model.resolve()), '--template', 'base', '--header',
                 '--author', 'Taylor Chen', '--threshold', '0.2', '--style', 'balanced',
                 '--max-words', '4', '--app-gates', '--cases', str(cases)]
        if stem == "context-followups-v1":
            flags.extend(['--screen-select', 'relevant'])
        if stem in HISTORY_CASES:
            flags.extend(['--history', str(P("eval/corpus") / cases.name), '--history-scope', 'conversation'])
        runs = []
        for label,exe in [('before',args.before),('after',args.after)]:
            out = args.out / (stem + '-' + label + '.json')
            print(stem, label, flush=True)
            subprocess.run([str(exe.resolve()), *flags, '--out', str(out)], check=True)
            runs.append(json.loads(out.read_text()))
        summary[stem] = compare(cases, runs)
        print(json.dumps(summary[stem], indent=2), flush=True)
        (args.out / 'comparison.json').write_text(json.dumps(summary, indent=2) + '\n')

if __name__ == '__main__':
    main()
