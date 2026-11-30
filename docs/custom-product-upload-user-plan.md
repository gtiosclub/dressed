# Custom product upload: user experience plan

Updated November 30, 2026. This is the intended user experience, not a claim that cloud uploads or the admin dashboard are live. It consolidates the latest product direction; [implementation notes](product-contributions-implementation.md) describe the existing branch, and [the technical proposal](product-contribution-plan.md) contains backend and matching detail.

## What users are doing

A user can add a missing clothing product to the shared catalog using their own photos or a retailer link. Before creating a new product, they can identify an existing match and contribute useful information to it. Every public product passes review, and only approved, clean cutout imagery appears in the product feed.

Scanning clothing into a private closet is a separate flow. Neither a closet save nor a catalog submission automatically performs the other action. “Custom product” means a user-submitted catalog record; it does not imply that the user designed or manufactured the garment.

## Entry point and visual design

Working location: **My Closet → circular +**, beside Search Your Closet in the pieces/category views. This location was proposed and implemented as a working assumption; Neal has not explicitly answered the placement question. The + on Outfits continues to create an outfit.

The + opens a short sheet:

> **Missing something?**
>
> Add your own clothes.

- **Scan or Upload** is the primary action for adding privately to My Closet. It opens the existing camera/photo review flow.
- **Contribute a Product** is a separate secondary action under “Help build the catalog.” Its explanation says submissions are reviewed before appearing publicly.

Do not put an Add Product action on Discovery or a My Contributions button on the profile. Product details may retain the contextual Suggest an Edit action. Submission status is accessible from the contribution flow itself.

Reuse the Dressed design system: DSFloatingActionButton with TablerPlus, existing primary/secondary button styles, DSCircleButton for closing, and shared typography, spacing and colors. Use one clear primary action per step, generous photo previews and short explanations. The sheet scrolls and expands for larger text. Do not create another tab or a competing floating action on Discovery.

## Screen-by-screen flow

### 1. Choose a starting point

Title: **Contribute to the shared catalog**.

Offer **Upload Photos** and **Paste a Link**. Explain that this submits a product for others to discover and does not add it to the user's private closet. A link is optional for photo submissions.

An unfinished submission can be resumed. Draft recovery should prevent lost work without presenting local storage or backend configuration as part of the normal product experience. If the service is unavailable, say so honestly and retain the user's input; never show “Submitted” for an unsent draft.

### 2. Add photos or review the imported link

Allow up to eight photos of the same product: front, back, detail, label, or other helpful angles. Let the user remove, reorder and nominate a preferred cover. Label this a **proposed cover**, since it still needs image approval. Different garments need separate submissions; a different color can be a related variant.

For a retailer link, show extracted information when available and let the user correct it. Unsupported or failed extraction offers manual details and photo upload without discarding the link. Automatic extraction is planned behavior, not guaranteed in the current app.

Show upload progress and retry only failed photos. Keep completed uploads on retries and strip location metadata from public derivatives.

Copy:

> Your photos help identify the product. Only approved product images appear in Discovery.

### 3. Review product details

Require a product name and category, plus either usable photos or a product link. Brand, color, style code and source link are optional supporting details. Unknown values stay unknown; do not invent a brand, price or shopping URL.

Make extracted values distinguishable from user-entered values. The user can correct details before matching or submission.

### 4. Check existing products

Title: **Is your item already here?**

Show a short candidate list with images, name, brand/color when known, and an understandable reason such as “Same product link” or “Looks similar.” Selecting a candidate opens a side-by-side comparison.

| Choice | Result |
| --- | --- |
| Same Product | Propose adding useful photos/details to that record; reuse its approved public cover. |
| Different Color or Version | Propose a related variant for review. |
| None Match | Continue as a proposed new product. |
| Not Sure | Ask the reviewer to help identify it. |

Visual similarity and repeated descriptions do not prove identity. User selection never automatically merges products. Simultaneous submissions of the same item must converge on one reviewed record without losing credit.

### 5. Review and consent

Summarize the proposed product, match/variant choice, source link and attribution. Clearly separate private review photos from proposed public imagery. A raw submission photo is not a preview of what will automatically appear in the feed.

Offer public handle credit or “Community contributor.” Require explicit permission to use the submitted details and approved photo derivatives publicly. Private closet originals are never silently exposed.

Primary action: **Submit for Review**. The receipt appears only after the server acknowledges the submission. Prevent double submission, preserve retry identity and allow safe recovery after an interrupted response.

### 6. Status and follow-up

Keep status inside the contribution flow, not behind a profile button. Proposed states:

| State | What the user sees or can do |
| --- | --- |
| Draft | Continue editing; it has not been submitted. |
| Uploading | Progress and cancellation/retry without duplicate submissions. |
| In Review | Submission received; not yet published. |
| Changes Requested | A specific reason and an action to revise photos/details. |
| Accepted, Awaiting Cover | Product information accepted; a clean cover is still needed before feed publication. |
| Published / Added to Existing Product | What was accepted, public credit and points actually awarded. |
| Not Accepted | A clear reason; no points awarded. |

These UX states are implemented in the current branch’s native/API flow; production deployment and real-account acceptance remain pending. Do not imply an immediate review turnaround; reviewer ownership and response time are TBD.

## Admin review and feed quality

A private admin queue contains submitted photos, source evidence, suggested matches, proposed details/credit and a cutout preview. The reviewer can match an existing product, approve a new product, request changes or reject it with a reason. Keep a decision history and enforce reviewer permissions on the backend.

Product approval and image approval are independent. A legitimate retailer link can still have an unusable photo. A photo-only product can be accepted without pretending it has retailer verification.

Public product imagery must have:

- One clearly isolated clothing item with an accurate, clean cutout.
- No people, background scenery, text or watermarks.
- Consistent framing and enough resolution for a sharp tile.
- Preserved garment shape/details; no invented missing parts.

Background removal can prepare a draft, but a reviewer approves the result. Request a better source when necessary. No raw-image fallback is allowed in the product feed. Replacement covers need review too. OOTD outfit posts are a separate content type and are not subject to the isolated-product composition rule.

## Attribution, verification and points

Use **Added by [handle]** or **Imported by [handle]**. Reserve “Created by” for an actual maker/designer claim. Retain credit from useful later contributions and preserve attribution when duplicates merge.

**Retailer link checked** means supported source evidence was checked against the product and variant. Show its source/date and allow it to become Needs Recheck. A pasted link alone earns no badge. This is not an authenticity or ownership guarantee, and it does not approve the user's photos.

The profile displays a small, noninteractive **Tabler star + points total** to the right of identity information, with an accessible layout for narrow screens. No history sheet opens when tapped. Load the total from the server; show a dash when unavailable rather than a false zero.

Current proposed rewards: new useful product 10, useful confirmed match 5, useful photos/details 3, newly checked retailer evidence 5. Award at most once per person/product after acceptance. No points for merely selecting a match, uploading, retrying, repeating information or receiving a rejection. Exact amounts remain tunable; no cash value or leaderboard is planned.

## Delivery and acceptance

1. Finish this user flow with the shared design system and explicit private/public destinations.
2. Connect authenticated submissions and private media to durable cloud services; local recovery remains a convenience, not the only persistence.
3. Add the admin queue, requested changes and independent cover approval before opening public intake.
4. Connect approved products, attribution, verification and server-awarded points to the app.

Acceptance checks: photo-only and link submissions; interrupted uploads; repeated/simultaneous duplicates; same-product and variant choices; consent; unauthorized access; requested changes; clean-cover-only publication; correct credit and once-only rewards. Use focused automated checks for backend ownership and reward rules. Neal prefers hands-on phone testing; reserve extensive automated UI testing for the completed larger feature.

## Operations and open decisions

- Blaze billing is enabled for `out-fitted`. The checked budget is $20/month with alerts at $10, $18 and $20; this is not a hard spending cap.
- Check spend and unusual usage before/after cloud rollout and at meaningful development milestones. No unattended monitoring schedule or automatic shutdown has been configured. Do not treat usage counts as dollar spend.
- Remaining decisions: confirm the My Closet placement; select the initial reviewer and expected review time; define draft/evidence retention and the exact image-resolution threshold.
- This document does not deploy services, change billing or create student assignments. See [cloud rollout](product-contributions-cloud.md) for the newly implemented dashboard and deployment boundaries.
