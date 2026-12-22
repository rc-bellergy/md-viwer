window.MathJax = {
    tex: {
        inlineMath: [['\\(', '\\)']],
        displayMath: [['\\[', '\\]']],
        processEscapes: false,
        processEnvironments: false
    },
    options: {
        ignoreHtmlClass: 'omd-no-math',
        processHtmlClass: 'omd-math'
    },
    svg: {
        fontCache: 'none'
    },
    startup: {
        typeset: false
    }
};
