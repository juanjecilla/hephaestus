export function GoodPage() {
  return (
    <main>
      <h1>Workspace</h1>
      <p>Create a task and assign an owner.</p>
      <form>
        <label htmlFor="task">Task name</label>
        <input id="task" name="task" />
        <button type="submit">Create task</button>
        <button type="button">Cancel</button>
      </form>
    </main>
  );
}
