<script>
  import { onMount } from "svelte";
  import SourceView from "./SourceView.svelte";

  let stages = $state(null);
  let error = $state(null);
  let currently_inspected = $state(null);
  let selected_stages = $state([0, 1]);
  let hovered_span = $state(null);
  let selected_window = $state(0);

  function loadWebui() {
    if (globalThis.webui) return Promise.resolve();

    return new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = "webui.js";
      script.onload = resolve;
      script.onerror = () => reject(new Error("failed to load webui.js"));
      document.head.appendChild(script);
    });
  }

  async function waitForConnection() {
    for (let attempts = 0; attempts < 100; attempts++) {
      if (globalThis.webui.isConnected()) return;
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    throw new Error("timed out waiting for WebUI connection");
  }

  onMount(async () => {
    try {
      await loadWebui();
      await waitForConnection();
      stages = JSON.parse(await globalThis.webui.call("getStages"));
    } catch (err) {
      error = `Failed to get stages: ${err}`;
    }
  });
</script>

<div class="p-[5px] w-screen h-screen overflow-hidden">
  {#if error}
    <p class="text-red-500">
      {error}
    </p>
  {:else if stages}
    <div class="flex h-full min-h-0">
      <div class="min-w-135 w-fit">
        <div class="flex flex-col w-full min-w-100 h-full min-h-0">
          <div class="flex-1 min-h-0 overflow-auto card">
            {#if currently_inspected}
              <table>
                {#each currently_inspected as data}
                  <tr>
                    <td class="pr-5">{data.key}</td>
                    <td>{data.value}</td>
                  </tr>
                {/each}
              </table>
            {/if}
          </div>
          <div class="card">
            <ul>
              {#each stages as stage, i}
                <li>
                  <button
                    class="hover:bg-[#191919] px-2 w-full text-left
                      {i == selected_stages[selected_window]
                      ? 'bg-[#191919]'
                      : ''}"
                    onclick={() => (selected_stages[selected_window] = i)}
                  >
                    {#if stage.success}
                      {stage.success.name}
                    {:else}
                      Error
                    {/if}
                  </button>
                </li>
              {/each}
            </ul>
          </div>
        </div>
      </div>
      <SourceView
        bind:currently_inspected
        {stages}
        bind:selected_window
        window_number={0}
        current_stage={selected_stages[0]}
        bind:hovered_span
      />
      <SourceView
        bind:currently_inspected
        {stages}
        bind:selected_window
        window_number={1}
        current_stage={selected_stages[1]}
        bind:hovered_span
      />
    </div>
  {:else}
    <p class="text-neutral-100">Loading...</p>
  {/if}
</div>
