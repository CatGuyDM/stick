Real output from a Slurm 23.11.6 cluster, captured on 2027-01-01 over SSH in a login
shell, the way Stick runs its commands. Each file holds what one command printed:

- squeue.txt: `squeue -u "$USER" -h -o '%i|%j|%P|%T|%M|%l|%D|%R'`
- sacct.txt: `SLURM_TIME_FORMAT=%s sacct -u "$USER" -X -n -P -S now-2days -o JobID,JobName,Partition,State,Elapsed,ExitCode,End`
- scontrol-pending.txt: `scontrol show job <id>` for a waiting job
- scontrol-gone.txt: the error `scontrol show job <id>` printed for a job that had ended
- sacct-error.txt: the error sacct printed when asked for a field it doesn't have (StdOut)

Before they were saved here, the user name became testuser, the user ID 123456, the
account, group and folder names neutral ones, the job names neutral ones such as train1,
and every job ID was raised by 29,000,000. Nothing else changed, spacing included.
