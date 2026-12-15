include { toYaml } from './utils.nf'

process SENSITIVITY {
    conda "$projectDir/decision_support_uq/environment.yaml"
    publishDir { outdir }, mode: 'copy'

    input:
    val outdir
    val sensitivity_opts
    path engine_dir

    output:
    path "sensitivity.h5", emit: sensitivity

    script:
    def opts = sensitivity_opts.method == 'auto' ? sensitivity_opts + [method: null] : sensitivity_opts
    """
    echo "${toYaml(opts)}" > sensitivity_opts.yaml

    python -m nuctrans_fastuq.uq.sensitivity \
      --engine ${engine_dir}/engine.h5 \
      --config sensitivity_opts.yaml \
      --output sensitivity.h5
    """
}
