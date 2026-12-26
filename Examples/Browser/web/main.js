// The store lives in a worker, because a page's main thread cannot access files synchronously.
const worker = new Worker(new URL("worker.js", import.meta.url), { type: "module" });

worker.onmessage = ({ data }) => {
  if (data.error) {
    document.querySelector("#error").textContent = data.error;
  } else {
    document.querySelector("#count").textContent = data.count;
  }
};

for (const button of document.querySelectorAll("button")) {
  button.onclick = () => worker.postMessage(Number(button.dataset.times));
}

// Adds nothing, to show the count that the store has.
worker.postMessage(0);
