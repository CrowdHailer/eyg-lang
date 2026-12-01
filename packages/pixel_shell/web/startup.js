// xterm replaces the terminal's row elements on resize. Stock sailfish ships
// Chromium 74, before ParentNode.replaceChildren was available.
if (!Element.prototype.replaceChildren) {
  Object.defineProperty(Element.prototype, 'replaceChildren', {
    configurable: true, writable: true, value: function() {
      var next = document.createDocumentFragment();
      next.append.apply(next, arguments);
      this.textContent = '';
      this.appendChild(next);
    }
  });
}

// Even a bundle parse error must not leave the Home screen blank.
window.addEventListener('error', function(event) {
  var message = document.createElement('pre');
  message.style.whiteSpace = 'pre-wrap';
  message.textContent = 'EYG terminal error: ' + event.message + ' (line ' + event.lineno + ')';
  document.body.insertBefore(message, document.body.firstChild);
});
