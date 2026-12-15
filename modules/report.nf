process REPORT {
    conda "$projectDir/decision_support_report/environment.yaml"
    publishDir { outdir }, mode: 'copy'

    input:
    val outdir
    path build_script
    path analysis

    output:
    path "report.pdf", emit: report

    script:
    """
    python ${build_script} --analysis ${analysis} --scenario ${analysis}/params.yaml --output report.pdf
    """
}

// the comparison of several runs: the datastore folder of the analysis of each site, in the order of the labels (not staged: the hashes in its path name the content)
process COMPARE {
    conda "$projectDir/decision_support_report/environment.yaml"
    publishDir { "$projectDir/datastore/comparisons/${name}" }, mode: 'copy'

    input:
    path compare_script
    path build_script
    path regions
    val name
    val title
    val labels
    val run_dirs

    output:
    path "comparison.pdf", emit: report
    path "figures", emit: figures

    script:
    def scenarios = [labels, run_dirs].transpose().collect { label, dir -> "\"${label}=${dir}\"" }.join(' ')
    """
    PYTHONPATH=. python ${compare_script} --scenarios ${scenarios} --regions ${regions} --title "${title}" --output-dir .
    """
}
