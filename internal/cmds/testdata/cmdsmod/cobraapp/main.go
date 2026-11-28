// The cobra style: package-level commands joined in init with AddCommand.
package main

import (
	"github.com/spf13/cobra"
)

var rootCmd = &cobra.Command{Use: "site", Short: "a static site generator"}

var serveCmd = &cobra.Command{
	Use:     "serve [flags]",
	Aliases: []string{"server"},
	Short:   "run a server",
	Long:    "serve runs the site's server until it is stopped.",
	RunE:    runServe,
}

var addr string

func init() {
	serveCmd.Flags().StringVarP(&addr, "addr", "a", ":8080", "address to listen on")
	rootCmd.PersistentFlags().Bool("verbose", false, "log more")
	fs := serveCmd.Flags()
	fs.Int("workers", 4, "worker count")
	_ = serveCmd.MarkFlagRequired("addr")
	rootCmd.AddCommand(serveCmd, newVersionCmd())
	serveCmd.AddCommand(&cobra.Command{Use: "status", Run: func(cmd *cobra.Command, args []string) { status() }})
}

func newVersionCmd() *cobra.Command {
	c := &cobra.Command{Use: "version"}
	c.Run = printVersion
	return c
}

func main() { _ = rootCmd.Execute() }

func runServe(cmd *cobra.Command, args []string) error { return nil }
func printVersion(cmd *cobra.Command, args []string)   {}
func status()                                          {}
