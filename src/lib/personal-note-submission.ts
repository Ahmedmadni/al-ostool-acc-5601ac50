/** Coalesce concurrent submissions of the current personal-note form only. */
export function createPersonalNoteSubmissionGate() {
  let inFlight = false;

  return async function submitOnce(submit: () => Promise<void>): Promise<void> {
    if (inFlight) return;
    inFlight = true;
    try {
      await submit();
    } finally {
      inFlight = false;
    }
  };
}
