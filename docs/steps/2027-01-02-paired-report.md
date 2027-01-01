# Pair two saved revisions by condition and repeat

The nightly speed.tsv page already judges drift against noise on one Mac.
This separate, read-only comparison is for two explicitly paired revisions.
It leaves record.py and its thresholds alone. It launches no workloads.

Use python3 -B Scripts/speed-record/paired.py rows.jsonl old new, optionally
with --json. Each line is a JSON object. A small invented example follows.

```jsonl
{"revision":"old","pair":"1","scenario":"scroll","stage":"arrival","state":"ok","conditions":{"environment":"example","geometry":"5120x2880","format":"HEVC-444-8","path":"direct","workload":"scroll-v1","protocol":"arrival-v1"},"data":{"closed":"done","invalid_ages":0,"gap_max_ms":250}}
{"revision":"new","pair":"1","scenario":"scroll","stage":"arrival","state":"ok","conditions":{"environment":"example","geometry":"5120x2880","format":"HEVC-444-8","path":"direct","workload":"scroll-v1","protocol":"arrival-v1"},"data":{"closed":"done","invalid_ages":0,"gap_max_ms":230}}
```

Use the actual commit or artifact identity as revision. Pair is the planned
repeat ID on both sides. Use unique IDs, including session or crop labels.
Declare machine and OS, capture and received geometry, actual codec, chroma
and depth, path, workload schedule and measurement protocol. Add conditions
for every other controlled factor including bitrate, encoder and sample
duration. All condition fields must match exactly. For synthetic traffic
declare a synthetic format. Keep unmatched or invalid observations visible
using state excluded and the planned fields with null values. Rows absent
from both sides cannot be counted. Record expected coverage separately.

Copy a report object into data. Only the fields in FIELDS are compared.

- arrival uses completed video receipts with closed done and invalid_ages 0.
- desktop uses scenario tick counts, dimensions and optional software encoding.
- recovery uses the maximum observed wait when complete and the unobserved
  count. Read these together. A missing wait never counts as fast.
- picture needs alignment center. Keep the same crop and content IDs.
  Missing PSNR for exact luma stays undefined. Check exact_luma separately.
- display accepts independently observed buffer and input marker intervals.
  gap500 and gap1000 count gaps of at least 500 and 1000 ms respectively.
  leading_ms and trailing_ms include the edges of the observation interval.
  Report missed polls in polls_lost. A positive count excludes the row.
  Define clock endpoints, drop counter, sampler and normalization in protocol.

For each metric compute medians over complete pairs only. Delta is the
median of candidate minus base within repeats. Opposing signs give mixed.
A zero median otherwise gives unchanged. Byte totals and resource use are
context. Direction is descriptive even with one pair. It sets no CI policy,
noise threshold, statistical significance or global winner. Run
python3 -B Scripts/speed-record/test_paired.py for the known answers.
