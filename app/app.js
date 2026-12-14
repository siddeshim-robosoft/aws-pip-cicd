(function () {
  var status = document.getElementById("deploy-status");

  function show(id, value) {
    var node = document.getElementById(id);
    if (node && value) {
      node.textContent = value;
    }
  }

  function fail(message) {
    status.textContent = "Unavailable";
    status.dataset.state = "bad";
    console.error(message);
  }

  fetch("version.json", { cache: "no-store" })
    .then(function (response) {
      if (!response.ok) {
        throw new Error("version.json returned HTTP " + response.status);
      }
      return response.json();
    })
    .then(function (data) {
      if (data.application !== "AWS CI/CD PIP Demonstration") {
        throw new Error("Unexpected application name");
      }
      show("app-version", data.version);
      show("deploy-time", data.deployedAt);
      show("environment", data.environment);
      show("source-revision", data.sourceRevision);
      status.textContent = "Running";
      status.dataset.state = "ok";
    })
    .catch(fail);
})();
