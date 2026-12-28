package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"

	"golang.org/x/term"

	"covey/internal/orgconfig"
)

const orgConfigUsage = `usage: covey config <command> [flags] <dir>

  validate <dir>          check the directory, without an instance
  plan [-prune] [-detailed-exitcode] <dir>
                          show what apply would change (changes nothing)
                          -detailed-exitcode: 0 no steps, 1 error, 2 planned steps
  apply [-prune] [-yes] <dir>
                          show it, ask, and carry it out
  export [-force] <dir>   write the organisation into the directory

plan, apply and export work on the instance in COVEY_URL with the API key in
COVEY_TOKEN (Account → API keys).`

// isOrgConfig tells the commands on a directory apart from "config lint",
// which reads the database.
func isOrgConfig(args []string) bool {
	if len(args) == 0 {
		return false
	}
	switch args[0] {
	case "validate", "plan", "apply", "export":
		return true
	}
	return false
}

// A successful plan with actionable steps, distinct from a planning error.
var errPlanChanges = errors.New("plan has changes")

// runOrgConfig: agents as code (spec/02). The commands are an API client, so
// they run wherever the directory is — a CI job needs the binary and a key,
// and neither the database nor the master key.
func runOrgConfig(ctx context.Context, args []string, in *os.File, out io.Writer) error {
	cmd := args[0]
	fl := flag.NewFlagSet("covey config "+cmd, flag.ContinueOnError)
	fl.Usage = func() { fmt.Fprintln(fl.Output(), orgConfigUsage) }
	var prune, yes, force, detailed bool
	switch cmd {
	case "plan":
		fl.BoolVar(&detailed, "detailed-exitcode", false, "")
		fl.BoolVar(&prune, "prune", false, "")
	case "apply":
		fl.BoolVar(&prune, "prune", false, "")
		fl.BoolVar(&yes, "yes", false, "")
	case "export":
		fl.BoolVar(&force, "force", false, "")
	}
	if err := fl.Parse(args[1:]); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return nil
		}
		return err
	}
	if fl.NArg() != 1 {
		return errors.New(orgConfigUsage)
	}
	dir := fl.Arg(0)

	if cmd == "export" {
		c, err := orgConfigClient()
		if err != nil {
			return err
		}
		notes, err := orgconfig.Export(ctx, c, dir, force)
		if errors.Is(err, orgconfig.ErrNotEmpty) {
			return fmt.Errorf("%w — -force overwrites it", err)
		}
		if err != nil {
			return err
		}
		printList(out, "Left out:", notes)
		fmt.Fprintln(out, "Written to "+dir)
		return nil
	}

	cfg, err := orgconfig.Load(dir)
	if err != nil {
		return err
	}
	if cmd == "validate" {
		fmt.Fprintf(out, "ok: %d agents, %d library skills, %d workflows\n", len(cfg.Agents), len(cfg.Skills), len(cfg.Workflows))
		return nil
	}
	c, err := orgConfigClient()
	if err != nil {
		return err
	}
	plan, err := orgconfig.MakePlan(ctx, c, cfg, orgconfig.Options{Prune: prune})
	if err != nil {
		return err
	}
	printPlan(out, plan)
	if detailed && len(plan.Steps) > 0 {
		return errPlanChanges
	}
	if cmd == "plan" || len(plan.Steps) == 0 {
		return nil
	}
	if !yes {
		if !term.IsTerminal(int(in.Fd())) {
			return errors.New("apply asks before it changes anything, and there is no terminal to ask on — -yes answers it")
		}
		fmt.Fprintf(out, "\nMake these %d changes on %s? Only \"yes\" goes ahead: ", len(plan.Steps), os.Getenv("COVEY_URL"))
		answer, _ := bufio.NewReader(in).ReadString('\n')
		if strings.TrimSpace(answer) != "yes" {
			return errors.New("nothing changed")
		}
	}
	fmt.Fprintln(out, "\nApplying:")
	before := len(plan.Warnings)
	err = plan.Apply(ctx, indent{out})
	printList(out, "Warnings:", plan.Warnings[before:])
	if err != nil {
		return err
	}
	fmt.Fprintf(out, "\n%d changes made.\n", len(plan.Steps))
	return nil
}

func orgConfigClient() (*orgconfig.Client, error) {
	c, err := orgconfig.NewClient(os.Getenv("COVEY_URL"), os.Getenv("COVEY_TOKEN"))
	if err != nil {
		return nil, fmt.Errorf("%w — set COVEY_URL and COVEY_TOKEN", err)
	}
	return c, nil
}

func printPlan(out io.Writer, p *orgconfig.Plan) {
	if len(p.Steps) == 0 {
		fmt.Fprintln(out, "No changes: the instance matches the directory.")
	} else {
		var lines []string
		for _, s := range p.Steps {
			lines = append(lines, s.String())
		}
		printList(out, fmt.Sprintf("%d changes:", len(lines)), lines)
	}
	printList(out, "Not in the directory, stays as it is:", p.Kept)
	printList(out, "Warnings:", p.Warnings)
}

func printList(out io.Writer, title string, lines []string) {
	if len(lines) == 0 {
		return
	}
	fmt.Fprintln(out, title)
	for _, l := range lines {
		fmt.Fprintln(out, "  "+l)
	}
}

// indent puts applied steps under their heading.
type indent struct{ out io.Writer }

func (i indent) Write(b []byte) (int, error) {
	if _, err := io.WriteString(i.out, "  "); err != nil {
		return 0, err
	}
	return i.out.Write(b)
}
