/*
 * Candidate Matching tab only (03-12-2026). Loaded by c-candidate-matching with loadStyle.
 * Every rule starts with .cm-app, so nothing outside the Candidate Matching tab changes.
 * It re-colours the embedded Qbay Home components (uploader, intake inbox, Magic Search, matches list,
 * Fetch LinkedIn card) to the tab's theme: white at rest, teal only on hover and focus, no colour strip.
 * Their own CSS files are not changed.
 */
.cm-app c-intake-uploader,
.cm-app c-intake-inbox,
.cm-app c-intake-row,
.cm-app c-searchablity-using-ai,
.cm-app c-opportunity-matches,
.cm-app c-linkedin-fetch {
    --qb-plum: #0f6b63;
    --qb-plum-dark: #0b4f4a;
    --qb-plum-soft: #f1faf8;
    --qb-orange: #12867c;
    --qb-orange-soft: #f1faf8;
    --qb-teal: #12867c;
    --qb-teal-soft: #f1faf8;
    --qb-ink: #14272b;
    --qb-muted: #66787d;
    --qb-line: #e6ecee;
    --qb-surface: #ffffff;
    --qb-canvas: #ffffff;
    --qb-strip: transparent;
    --qb-shadow: none;
    --slds-c-button-brand-color-background: #ffffff;
    --slds-c-button-brand-color-border: #d5dee1;
    --slds-c-button-brand-text-color: #0f6b63;
    --slds-c-button-brand-color-background-hover: #12867c;
    --slds-c-button-brand-color-border-hover: #12867c;
    --slds-c-button-brand-text-color-hover: #ffffff;
    --slds-c-button-neutral-color-border: #d5dee1;
    --slds-c-button-neutral-color-background-hover: #f1faf8;
    --slds-c-button-text-color: #14272b;
    --slds-c-button-text-color-hover: #0f6b63;
    --slds-c-button-radius-border: 999px;
    --slds-c-input-color-border-focus: #1fa294;
    --slds-c-textarea-color-border-focus: #1fa294;
    --slds-c-combobox-color-border-focus: #1fa294;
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
    border-color: #b7e3dc;
    box-shadow: 0 8px 24px rgba(15, 107, 99, 0.08), 0 1px 2px rgba(20, 39, 43, 0.04);
}
.cm-app .qb-head-icon {
    background: #ffffff;
    transition: background 160ms ease, border-color 160ms ease;
}
.cm-app .qb-panel:hover .qb-head-icon {
    background: #f1faf8;
    border-color: #ddf2ee;
}

/* v21: the stage path hides the label of finished stages (an SLDS flip effect with no icon behind it), which left
   blank boxes. Inside Candidate Matching only, show the label with a tick. */
.cm-app c-opportunity-path-component .slds-path__item.slds-is-complete .slds-path__title {
    transform: none !important;
    backface-visibility: visible !important;
    color: #0b4f4a;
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
