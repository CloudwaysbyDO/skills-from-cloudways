**SEO run for {{site}}** ({{date}})
Run id {{run_id}} on {{platform}}{{#framework}} ({{framework}}){{/framework}}

**Summary**
Crawled {{urls_crawled}} URLs. Found {{issues_total}} issues ({{blocking}} blocking, {{high}} high).
{{#wordpress}}Fixed {{applied}} on the live site.{{/wordpress}}{{#node}}Prepared {{applied}} fixes on branch {{branch}}. Not live until merged and deployed.{{/node}}
{{awaiting}} need your approval. {{recommend}} need a human.

{{#node}}
**Pull request**
{{pr_url}}{{^pr_url}}Branch {{branch}} is pushed. Open a PR from it into {{base_branch}}.{{/pr_url}}
{{/node}}

**Fixed this run**
{{#applied_items}}
{{id}} {{reason}}{{#url}} on {{url}}{{/url}}{{#files}} ({{files}}){{/files}}
{{/applied_items}}

**Needs approval**
Reply "approve c3 c7", "approve all high" or "skip c3".
{{#approval_items}}
{{id}} {{severity}} {{reason}}
  Now: {{before}}
  Proposed: {{after}}
{{/approval_items}}

**Needs a human**
{{#recommend_items}}
{{severity}} {{reason}} ({{affected}} URLs)
{{/recommend_items}}

**Since last run**
Resolved {{resolved}}. New {{new}}. Regressions {{regressions}}.

**Core Web Vitals (home page)**
LCP {{lcp}}  CLS {{cls}}  INP {{inp}}

Undo this run anytime with "rollback {{run_id}}".
