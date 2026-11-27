#!/usr/bin/env python3
"""Read-only publication check; prints paths/categories, never matched secret values."""
import pathlib,re,subprocess,sys
root=pathlib.Path(__file__).resolve().parents[1]
rules={"private key":r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----", "credential-shaped token":r"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|sk-(?:proj-)?[A-Za-z0-9_-]{24,}|ntn_[A-Za-z0-9]{25,}|AKIA[A-Z0-9]{16})", "absolute personal home path":r"/Users/[^/\s]+/"}
files=[p for d in ['Sources','Tests','Helpers','Resources'] for p in (root/d).rglob('*') if p.is_file()]
findings=[]
for p in files:
 text=p.read_bytes().decode('utf-8',errors='ignore')
 for label,pattern in rules.items():
  if re.search(pattern,text):findings.append((str(p.relative_to(root)),label))
for path,label in findings: print(f'{path}: {label}')
print(f'Checked {len(files)} files; {len(findings)} findings. This heuristic check is not a guarantee and does not inspect Git history or images.')
sys.exit(bool(findings))
