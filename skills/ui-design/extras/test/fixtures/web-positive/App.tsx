import { Sparkles } from "lucide-react";

export function BadPage() {
  return (
    <main className="bg-grid fade-in">
      <span className="uppercase tracking-wider text-xs">NEW FEATURE</span>
      <h1>Good morning, Alex</h1>
      <h2>Seamless workflows that supercharge your team</h2>
      <p>Trusted by 10,000+ happy customers.</p>
      <p>Fast · Simple</p>
      <span>01</span>
      <p>Oops! Something went wrong.</p>
      <button type="submit">Submit</button>
      <button className="no-scrollbar">Save</button>
      <Sparkles aria-hidden="true" />
    </main>
  );
}
