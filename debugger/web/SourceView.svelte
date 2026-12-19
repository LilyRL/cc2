<script type="text/javascript">
  let {
    currently_inspected = $bindable(),
    selected_window = $bindable(),
    hovered_span = $bindable(),
    stages,
    current_stage,
    window_number,
  } = $props();

  function rangeContains(val, min, max) {
    return val >= min && val <= max;
  }

  function sameSource(a, b) {
    if (!a || !b || a.is_generated !== b.is_generated) {
      return false;
    }
    if (a.is_generated) {
      return true;
    }
    return a.file_id.raw === b.file_id.raw;
  }

  function tokenInside(span, highlighted) {
    if (!span || !highlighted) {
      return false;
    }

    if (!sameSource(span.source, highlighted.source)) {
      return false;
    }

    return (
      rangeContains(span.start, highlighted.start, highlighted.end) &&
      rangeContains(span.end, highlighted.start, highlighted.end)
    );
  }

  let syntax = $derived(stages[current_stage]?.success?.syntax ?? []);

  let runs = $derived.by(() => {
    const highlighted = syntax.map((element) =>
      element.token ? tokenInside(element.token.span, hovered_span) : false,
    );

    // Include spaces between two highlighted tokens in the same run.
    for (let i = 1; i < syntax.length - 1; i++) {
      if (syntax[i].space && highlighted[i - 1] && highlighted[i + 1]) {
        highlighted[i] = true;
      }
    }

    const result = [];
    let current = null;

    for (let i = 0; i < syntax.length; i++) {
      const element = syntax[i];
      if (element.newlines) {
        current = null;
        result.push({ highlighted: false, items: [element] });
        continue;
      }

      const is_highlighted = highlighted[i];
      if (current && current.highlighted === is_highlighted) {
        current.items.push(element);
      } else {
        current = { highlighted: is_highlighted, items: [element] };
        result.push(current);
      }
    }

    return result;
  });
</script>

{#snippet renderElement(element, is_highlighted)}
  {#if element.token}
    {#if element.token.data}
      <button
        class="inline"
        onclick={() => (currently_inspected = element.token.data)}
        onmouseover={() => (hovered_span = element.token.span)}
        onfocus={() => (hovered_span = element.token.span)}
        onmouseleave={() => (hovered_span = null)}
      >
        <pre class="inline" style="color: {element.token.color};">{element.token
            .text}</pre>
      </button>
    {:else}
      <pre class="inline" style="color: {element.token.color};">{element.token
          .text}</pre>
    {/if}
  {:else if element.space}
    <pre class="inline">{" ".repeat(element.space)}</pre>
  {:else if element.newlines}
    {#each Array(element.newlines) as _}
      <br />
    {/each}
  {/if}
{/snippet}

<div
  class="flex-1 min-w-0 overflow-auto card p-0 border
         {selected_window == window_number
    ? 'border-[#6987C5]'
    : 'border-[#191919]'}"
  onclick={() => (selected_window = window_number)}
>
  <div class="flex">
    <div
      class="grid bg-neutral-900 text-neutral-500 items-right
          p-5 mr-5"
    >
      {#each Array(stages[current_stage].success.newlines).keys() as i}
        <div class="w-fit text-neutral-500">{i}</div>
      {/each}
    </div>
    <div class="flex-1 py-5">
      {#each runs as run}
        {#if run.highlighted}
          <span class="bg-[#FFD866]/20">
            {#each run.items as element}
              {@render renderElement(element, true)}
            {/each}
          </span>
        {:else}
          {#each run.items as element}
            {@render renderElement(element, false)}
          {/each}
        {/if}
      {/each}
    </div>
  </div>
</div>
