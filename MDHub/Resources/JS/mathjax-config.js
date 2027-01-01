window.MathJax = {
    tex: {
        packages: { '[-]': ['html', 'require', 'autoload'] },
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
