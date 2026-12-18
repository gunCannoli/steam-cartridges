/**
 * Step-by-step popup for linking a game data or achievements source (ADR-0122).
 * Drawn like the Add source window (add-service.tsx): WindowFrame, a titled section, status and buttons in the footer card.
 * Steps: input (skipped when source has no fields) -> finding (30 s) -> confirm -> saving (60 s) -> result (Retry / Close).
 */
import { useEffect, useRef, useState } from "react";
import { DialogButton, Field, PanelSection } from "@steambrew/client";
import { ActionRow, Blocks, BUTTON_STYLE, ItemRow, TextRows, WindowFrame } from "../components";
import {
    FIND_TIMEOUT_MS,
    SAVE_TIMEOUT_MS,
    timeoutText,
    withTimeout,
    type LinkChoice,
    type LinkSource,
    type WizardStep,
} from "./link-wizard-state";

export const WIZARD_SCALE = 0.3; // the Add source window's size (add-service.tsx ADD_SERVICE_SCALE): a longer list scrolls inside the frame

export function LinkWizard({ source, title, closeModal, onDone }: { source: LinkSource; title: string; closeModal?: () => void; onDone: () => void }) {
    const hasFields = source.fields.length > 0;
    const [values, setValues] = useState<string[]>(() => source.fields.map(() => ""));
    const [step, setStep] = useState<WizardStep>(() => (hasFields ? { at: "input" } : { at: "finding" }));
    const attempt = useRef(0);
    const doneCalled = useRef(false);

    const finish = () => {
        if (!doneCalled.current) {
            doneCalled.current = true;
            onDone();
        }
        closeModal?.();
    };

    async function runFind(query: string) {
        const token = ++attempt.current;
        setStep({ at: "finding" });
        try {
            const res = await withTimeout(source.find(query), FIND_TIMEOUT_MS);
            if (token !== attempt.current) return;
            if (res.error || res.choices.length === 0) {
                setStep({ at: "result", ok: false, text: res.error ?? "Nothing found.", failedAt: "find" });
                return;
            }
            setStep({ at: "confirm", choices: res.choices, picked: 0, note: res.note });
        } catch (err) {
            if (token !== attempt.current) return;
            const msg = (err as Error)?.message === "timeout" ? timeoutText(FIND_TIMEOUT_MS, source.local === true) : String((err as Error)?.message ?? err);
            setStep({ at: "result", ok: false, text: msg, failedAt: "find" });
        }
    }

    async function runSave(choice: LinkChoice) {
        const token = ++attempt.current;
        setStep({ at: "saving", choice });
        try {
            const res = await withTimeout(source.save(choice), SAVE_TIMEOUT_MS);
            if (token !== attempt.current) return;
            if (res.error) {
                setStep({ at: "result", ok: false, text: res.error, failedAt: "save", choice });
                return;
            }
            setStep({ at: "result", ok: true, text: res.message ?? `Saved ${choice.label}.` });
        } catch (err) {
            if (token !== attempt.current) return;
            const msg = (err as Error)?.message === "timeout" ? timeoutText(SAVE_TIMEOUT_MS) : String((err as Error)?.message ?? err);
            setStep({ at: "result", ok: false, text: msg, failedAt: "save", choice });
        }
    }

    useEffect(() => {
        if (!hasFields) {
            const q = source.parse([]);
            if (q !== undefined) void runFind(q);
        }
        return () => {
            attempt.current++;
        };
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, []);

    const query = source.parse(values);
    const retryFind = () => {
        if (hasFields) setStep({ at: "input" });
        else {
            const q = source.parse(values);
            if (q !== undefined) void runFind(q);
        }
    };

    // The status lives in the footer, beside the buttons, like the Add source window (add-service.tsx): progress
    // ends in "...", success starts with ✓, a failure is plain text (red).
    const message =
        step.at === "finding"
            ? `Searching ${source.name}...`
            : step.at === "saving"
              ? `Fetching ${step.choice.label}...`
              : step.at === "result"
                ? step.ok
                    ? `✓ ${step.text}`
                    : step.text
                : "";

    const footer = (
        <ActionRow message={message}>
            {step.at === "input" && (
                <DialogButton disabled={query === undefined} onClick={() => query !== undefined && void runFind(query)} style={BUTTON_STYLE}>
                    Search
                </DialogButton>
            )}
            {step.at === "confirm" && hasFields && (
                <DialogButton onClick={() => setStep({ at: "input" })} style={BUTTON_STYLE}>
                    Back
                </DialogButton>
            )}
            {step.at === "confirm" && (
                <DialogButton
                    disabled={!step.choices[step.picked]}
                    onClick={() => {
                        const picked = step.choices[step.picked];
                        if (picked) void runSave(picked);
                    }}
                    style={BUTTON_STYLE}
                >
                    Confirm
                </DialogButton>
            )}
            {step.at === "result" && !step.ok && (step.failedAt === "find" || step.choice) && (
                <DialogButton onClick={() => (step.failedAt === "save" && step.choice ? void runSave(step.choice) : retryFind())} style={BUTTON_STYLE}>
                    Retry
                </DialogButton>
            )}
            {step.at !== "saving" && (
                <DialogButton onClick={finish} style={BUTTON_STYLE}>
                    {step.at === "result" ? "Close" : "Cancel"}
                </DialogButton>
            )}
        </ActionRow>
    );

    const picked = step.at === "confirm" ? step.choices[step.picked] : step.at === "saving" || step.at === "result" ? step.choice : undefined;

    return (
        <WindowFrame footer={footer}>
            <PanelSection title={title}>
                <Blocks>
                    {step.at === "input" && (
                        <div>
                            {source.fields.map((f, idx) => (
                                <TextRows
                                    key={f.label}
                                    label={f.label}
                                    // Search's hint joins the last field (a row with no control of its own looked like a lost card).
                                    description={idx === source.fields.length - 1 ? `${f.description.replace(/[.]+$/, "")}. Search looks the game up first: nothing is saved until you confirm it.` : f.description}
                                    value={values[idx] ?? ""}
                                    onChange={(v) => setValues((prev) => prev.map((x, i) => (i === idx ? v : x)))}
                                    onKeyDown={(e) => {
                                        if (e.key === "Enter" && query !== undefined) void runFind(query);
                                    }}
                                />
                            ))}
                        </div>
                    )}
                    {step.at === "finding" && (
                        <ItemRow>
                            <Field label={`Searching ${source.name}`} description="Nothing is saved until you confirm the game" bottomSeparator="none" />
                        </ItemRow>
                    )}
                    {step.at === "confirm" && step.note && (
                        <ItemRow>
                            <Field label="Good to know" description={step.note} bottomSeparator="none" />
                        </ItemRow>
                    )}
                    {step.at === "confirm" &&
                        (step.choices.length === 1 ? (
                            <ItemRow>
                                <Field
                                    label={step.choices[0]!.label}
                                    description={[step.choices[0]!.details, step.choices[0]!.warning].filter(Boolean).join("\n")}
                                    bottomSeparator="none"
                                />
                            </ItemRow>
                        ) : (
                            <div>
                                {step.choices.map((c, idx) => (
                                    <ItemRow key={c.key}>
                                        <Field label={c.label} description={[c.details, c.warning].filter(Boolean).join("\n")} bottomSeparator="none">
                                            <DialogButton
                                                style={BUTTON_STYLE}
                                                disabled={step.picked === idx}
                                                onClick={() => setStep({ at: "confirm", choices: step.choices, picked: idx, note: step.note })}
                                            >
                                                {step.picked === idx ? "Selected" : "Select"}
                                            </DialogButton>
                                        </Field>
                                    </ItemRow>
                                ))}
                            </div>
                        ))}
                    {(step.at === "saving" || step.at === "result") && picked && (
                        <ItemRow>
                            <Field label={picked.label} description={[picked.details, picked.warning].filter(Boolean).join("\n")} bottomSeparator="none" />
                        </ItemRow>
                    )}
                </Blocks>
            </PanelSection>
        </WindowFrame>
    );
}
