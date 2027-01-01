window.MathJax = {
    tex: {
        inlineMath: [['\\(', '\\)']],
        displayMath: [['\\[', '\\]']],
        processEscapes: false,
        processEnvironments: false
    },
    options: {
        ignoreHtmlClass: 'mdhub-no-math',
        processHtmlClass: 'mdhub-math'
    },
    svg: {
        fontCache: 'none'
    },
    startup: {
        typeset: false
    }
};
