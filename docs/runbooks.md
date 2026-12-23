# Microsoft 365 Support Runbooks

Practical checklists for the most common Microsoft 365 / Entra ID /
Intune support tasks. Written for a small-to-medium NZ organisation
with a service desk ticket for every request.

**Golden rules (apply to every runbook):**

1. No ticket / no recorded approval, no change — especially for
   account, licence and access changes.
2. Verify identity before resetting anything. A convincing phone
   call is not verification.
3. Dry-run first: run toolkit scripts without `-Live`, then
   `-Live` (read-only), and only then `-Execute` where applicable.
4. Least privilege: use the narrowest admin role / Graph scope that
   does the job, and sign out of admin sessions when finished.
5. Write ticket notes as you go: what was requested, who approved,
   what was changed, how it was verified, and what remains.
6. Never touch break-glass / emergency-access accounts through
   normal joiner/leaver processes.

---

## 1. Joiner — new starter account

**Trigger:** HR/manager request with start date, role, department,
manager, licence type, and equipment needs.

### Checklist

- [ ] Ticket has manager approval and correct spelling of the name
      (check against the HR record, not just the email request).
- [ ] Check for an existing/returning account with the same name
      before creating a duplicate.
- [ ] Create the Entra ID user with the organisation's naming
      convention; set department, job title, manager, usage location
      (NZ) — usage location is required before licence assignment.
- [ ] Assign the approved licence only (e.g. Business Standard vs
      Premium is a cost/security decision, not a default).
- [ ] Add to role-based groups / distribution lists per the role
      template; avoid one-off direct permissions where a group exists.
- [ ] Enrol the device in Intune (Autopilot or Company Portal) and
      confirm it shows **compliant** before handover.
- [ ] Set a temporary password through the approved channel, force
      change at first sign-in, and register MFA with the user on
      day one — do not leave MFA "for later".
- [ ] Test sign-in, mailbox, Teams and one key business app with
      the user; confirm they can reach the help desk.
- [ ] Record account UPN, licence, groups and device name on the
      ticket; close only after the manager confirms day-one access.

**Common pitfalls:** wrong usage location blocking licence
assignment; mailbox provisioning delay (allow time, don't recreate
the account); MFA registered to a personal number without approval.

---

## 2. Mover — role/department change

**Trigger:** manager/HR request with effective date and what access
changes (adds *and* removes).

### Checklist

- [ ] List current group memberships, licences and app access
      before changing anything; save it to the ticket.
- [ ] Add new role access first, confirm it works, **then** remove
      old role access — unless the move is sensitive, in which case
      remove first and accept the gap.
- [ ] Update department, job title and manager attributes.
- [ ] Review licence tier: a move may justify upgrading *or*
      downgrading. Downgrading can remove mailbox/archive features —
      check data impact first.
- [ ] Check shared mailbox / SharePoint site ownership that was
      tied to the old role and hand it over explicitly.
- [ ] Confirm with both old and new managers that access is right;
      access creep usually comes from movers, not joiners.

---

## 3. Leaver — offboarding

**Trigger:** HR/manager notice with last working day/time and
handover instructions for mailbox, files and devices.

### Before the last day

- [ ] Record approval, last day/time, and who receives mailbox and
      OneDrive access. Agree retention with HR — do not improvise.
- [ ] Dry-run the plan:
      `.\Invoke-UserOffboarding.ps1 -UserPrincipalName <upn>`
      then read-only against the tenant with `-Live`.
- [ ] Identify devices (Intune), group memberships, shared mailbox
      ownership, scheduled meetings/Teams ownership, and any
      personal data the leaver is entitled to take.

### At the agreed time

- [ ] Execute the script (disable, revoke sessions, remove
      licences once handover is agreed):
      `.\Invoke-UserOffboarding.ps1 -UserPrincipalName <upn> -Live -Execute`
      Keep licences (`-KeepLicenses`) if mailbox handover is not
      ready — licence removal starts retention timers.
- [ ] Convert the mailbox to a shared mailbox and/or set forwarding
      **only** as approved; note the review/removal date on the
      ticket. Automatic forwarding to external addresses needs
      explicit approval.
- [ ] Grant the manager/nominated person OneDrive access via the
      admin centre; set a calendar reminder for the retention expiry.
- [ ] Remove the user from groups after reviewing the membership
      list the script reported (script does not do this for you).
- [ ] Retire/wipe company devices in Intune when returned; for
      BYOD, remove company data only (selective wipe), never a full
      wipe of a personal device without written agreement.
- [ ] Cancel/transfer recurring meetings and reassign owned
      SharePoint/Teams content as agreed.

### After

- [ ] Verify: account disabled, sessions revoked, licences freed
      (check with `Get-LicenseReport.ps1 -Live`), devices retired.
- [ ] Diary note to delete the account after the retention period;
      deletion is a separate approved step, never same-day by default.
- [ ] Close the ticket with the script log, approvals and handover
      details attached.

**Never:** delete the account immediately "to tidy up"; forward mail
externally on a verbal request; offboard a break-glass account.

---

## 4. MFA reset / lost phone

**Trigger:** user locked out, new phone, or authenticator reset.

### Checklist

- [ ] Verify identity using the organisation's process (manager
      callback, in-person ID, or Temporary Access Pass issued after
      verification). Do not reset MFA on the strength of knowing the
      user's name, manager or employee number alone.
- [ ] Check sign-in logs first: is this a genuine lockout, or
      repeated failed MFA prompts that could indicate an attack?
      Unexpected prompts the user did not initiate = escalate as a
      possible compromise, do not just reset.
- [ ] Revoke existing sessions if compromise is suspected; force a
      password change as well in that case.
- [ ] Require re-registration of MFA methods (Entra ID →
      Authentication methods) and walk the user through registering
      the new device while you are on the call.
- [ ] Confirm a successful sign-in with the new method before
      ending the call; remove stale methods (old phone number).
- [ ] Note verification method used on the ticket (not the secrets).

---

## 5. Device compliance triage (Intune)

**Trigger:** `Get-IntuneDeviceCompliance.ps1 -Live` report, a
Conditional Access block, or a user who cannot access email/Teams.

### Checklist

- [ ] Identify the device and primary user; check last sync time.
      A device that has not synced in 30+ days is a finding in
      itself — is it lost, replaced, or sitting in a drawer?
- [ ] Read the exact non-compliant setting in Intune (OS version,
      encryption, firewall, Defender, jailbreak/root) instead of
      telling the user "your device is non-compliant".
- [ ] Check whether the user is the device owner on record; shared
      or reassigned devices often have the wrong primary user.
- [ ] Remediate in order: sync/check-in → OS/app updates →
      encryption/antivirus → re-enrol only as a last resort.
- [ ] If the device is lost/stolen: escalate immediately for
      lock/wipe decision and account session revocation; do not
      wait for the next compliance report.
- [ ] If the device belongs to a leaver: follow the leaver runbook
      (retire company device / selective wipe BYOD).
- [ ] Re-check compliance state after remediation and record the
      setting that failed and the fix on the ticket; recurring
      failures usually mean a policy or hardware refresh issue.

---

## Ticket note template

```text
Request:        <what was asked, by whom>
Approval:       <manager/HR name + ticket/email reference>
Identity check: <method used, for resets/access changes>
Action taken:   <exact changes, script + switches if used>
Verification:   <how success was confirmed>
Remaining:      <handover, retention dates, follow-ups>
```
