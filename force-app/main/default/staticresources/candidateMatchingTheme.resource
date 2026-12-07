/*
 * Candidate Matching tab only (03-12-2026). Loaded by c-candidate-matching with loadStyle.
 * Every rule starts with .cm-app, so nothing outside the Candidate Matching tab changes.
 * It re-colours the embedded Qbay Home components (uploader, intake inbox, Magic Search, matches list,
 * Fetch LinkedIn card) to the tab's theme: CM-TH 07-12-2026: blue accent (#2f6fe4), navy ink, no colour strip.
 * Their own CSS files are not changed.
 */
.cm-app c-intake-uploader,
.cm-app c-intake-inbox,
.cm-app c-intake-row,
.cm-app c-searchablity-using-ai,
.cm-app c-opportunity-matches,
.cm-app c-linkedin-fetch {
    --qb-plum: #2458c6;
    --qb-plum-dark: #1b3f8b;
    --qb-plum-soft: #f2f6fe;
    --qb-orange: #2f6fe4;
    --qb-orange-soft: #f2f6fe;
    --qb-teal: #2f6fe4;
    --qb-teal-soft: #f2f6fe;
    --qb-ink: #1f2a44;
    --qb-muted: #5c6a80;
    --qb-line: #e2e7ef;
    --qb-surface: #ffffff;
    --qb-canvas: #ffffff;
    --qb-strip: transparent;
    --qb-shadow: none;
    --slds-c-button-brand-color-background: #2f6fe4;
    --slds-c-button-brand-color-border: #2f6fe4;
    --slds-c-button-brand-text-color: #ffffff;
    --slds-c-button-brand-color-background-hover: #2458c6;
    --slds-c-button-brand-color-border-hover: #2458c6;
    --slds-c-button-brand-text-color-hover: #ffffff;
    --slds-c-button-neutral-color-border: #cdd5e1;
    --slds-c-button-neutral-color-background-hover: #f2f6fe;
    --slds-c-button-text-color: #1f2a44;
    --slds-c-button-text-color-hover: #2458c6;
    --slds-c-button-radius-border: 999px;
    --slds-c-input-color-border-focus: #3d7ff0;
    --slds-c-textarea-color-border-focus: #3d7ff0;
    --slds-c-combobox-color-border-focus: #3d7ff0;
}
.cm-app .qb-panel::before,
.cm-app .hero::before {
    display: none;
}
.cm-app .qb-panel {
    box-shadow: none;
    transition: border-color 160ms ease, box-shadow 160ms ease;
}
.cm-app .qb-panel:hover {
    border-color: #c4d5f7;
    box-shadow: 0 8px 24px rgba(31, 42, 68, 0.08), 0 1px 2px rgba(31, 42, 68, 0.04);
}
.cm-app .qb-head-icon {
    background: #ffffff;
    transition: background 160ms ease, border-color 160ms ease;
}
.cm-app .qb-panel:hover .qb-head-icon {
    background: #f2f6fe;
    border-color: #e0e9fc;
}

/* v21: the stage path hides the label of finished stages (an SLDS flip effect with no icon behind it), which left
   blank boxes. Inside Candidate Matching only, show the label with a tick. */
.cm-app c-opportunity-path-component .slds-path__item.slds-is-complete .slds-path__title {
    transform: none !important;
    backface-visibility: visible !important;
    color: #1b3f8b;
}
.cm-app c-opportunity-path-component .slds-path__item.slds-is-complete .slds-path__title::before {
    content: '\2713  ';
}
.cm-app c-opportunity-path-component .slds-path__item.slds-is-complete .slds-path__stage {
    display: none !important;
}

/* CM-UI (07-12-2026): the stage path inside the job pane without its own card header, so there is no big gap above
   it. Put On Hold / Release sits on the same line, at the right of the path. The component itself is unchanged. */
.cm-app c-opportunity-path-component .slds-card {
    position: relative;
    margin: 0;
    border: 0;
    box-shadow: none;
    background: transparent;
    padding: 0;
}
.cm-app c-opportunity-path-component .slds-card__header {
    display: none;
}
.cm-app c-opportunity-path-component .slds-card__body {
    margin: 0;
    padding: 0;
}
.cm-app c-opportunity-path-component .path-controls {
    position: absolute;
    right: 0;
    top: 50%;
    transform: translateY(-50%);
    margin: 0;
    padding: 0;
}
.cm-app c-opportunity-path-component .slds-path {
    margin-right: 8.75rem;
    padding: 0;
}

/* CM-F6 (07-12-2026): inside Candidate Matching the uploader and the inbox fill their column (Qbay Home keeps its own width) */
.cm-app c-intake-uploader .uploader,
.cm-app c-intake-inbox .inbox {
    max-width: none;
}
