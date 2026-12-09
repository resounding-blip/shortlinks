---
name: explain-plan
description: Run terraform plan for infra/, save it to tfplan, and explain in plain words what it would make, change, replace and delete, and which changes lose links. Never applies.
argument-hint: "[-var 'name=value' ...]"
disable-model-invocation: true
---

# Explain the Terraform plan before I apply it

I am about to run `terraform -chdir=infra apply tfplan`. Run the plan, save it, and tell me in plain words what applying it would do, so I don't read past a change that loses every link.

## 1. Run the plan

Run exactly this, from the repo's root, and nothing else in its place:

```
terraform -chdir=infra plan -out=tfplan $ARGUMENTS
```

Whatever follows the plan command above is what I typed after `/explain-plan`; pass it on unchanged. The saved `tfplan` is the plan I will apply, so explain this run's output and no other.

If the plan fails, show me its error and stop. Don't guess at what it would have done, and don't run it again with other flags.

## 2. Never apply

Never run `terraform apply` or `terraform destroy`, in any form, and never look for another way to make or delete anything: not the AWS CLI, not a script. You read and explain; I apply, in my own terminal.

## 3. Read the markers, not the values I changed

Work out each change from the plan's own markers, never from which variable I passed or edited. A replacement can come from something nobody touched, such as the `aws_ami` data source finding a newer Amazon Linux image.

- `+` and `will be created`: made new
- `~` and `will be updated in-place`: changed where it stands; it is not deleted
- `-` and `will be destroyed`: deleted
- `-/+` or `+/-` and `must be replaced`: deleted and made again; the lines marked `# forces replacement` say which attribute forces it
- A `Plan: X to add, Y to change, Z to destroy.` line sums it up; check your list against it. `No changes.` means applying changes nothing.

Lines under "Objects have changed outside of Terraform" are not actions; mention them only if they explain a change.

## 4. What loses links

The links are rows in PostgreSQL. On the instance, PostgreSQL keeps its data in a Docker volume on the instance's own disk. So when the `aws_instance` is deleted, or replaced, its disk is deleted with it, and every link is lost; the new instance starts with an empty database and a new public address. An update in place keeps the instance and its disk, so it loses no link. Changing or replacing the security group alone loses no link, though it changes who can reach the app.

## 5. Answer

Answer in this order, briefly:

1. **The verdict, first line.** Either `LOSES EVERY LINK:` with the resource that is deleted or replaced, or `Safe: no link is lost.` or `No changes.`
2. **Each change, in plain English**, one line per resource, with its full address (such as `aws_instance.app`): made, changed in place (and what changes), deleted, or deleted and made again.
3. **Every replacement and every deletion**, flagged with ⚠️, each with the attribute that forces it (quote the `# forces replacement` line, before and after values) and whether it loses links, and why.
4. **The `Plan:` line**, quoted.
5. One line: the plan is saved in `infra/tfplan`; if I agree, I apply it myself with `terraform -chdir=infra apply tfplan`, after checking who I am with `aws sts get-caller-identity --query Arn --output text --no-cli-pager`. If the plan loses links, say again that it does, just above this line.
